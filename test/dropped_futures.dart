// Finds the futures nobody holds that can still fail.
//
// Three shapes lose a future without a word from the analyzer. One is a bare
// call in a body that is not `async`:
//
//     void initState() { super.initState(); _load(); }
//
// `unawaited_futures` looks at `async` bodies only. Another is an arrow that
// returns nothing, and the last a function that returns a future, handed over
// where a `void` one is expected:
//
//     void refresh() => _load();
//     IconButton(onPressed: busy ? null : _paste)
//
// A few that expect a future drop it all the same: [_drops].
//
// Dropping one is fine when it cannot fail. When it can, the failure reaches
// the zone: `[uncaught]` in the log with nothing saying which operation it was,
// a crash in Sentry, and nothing on screen.
//
// So this does not count what is dropped - most of it cannot fail - but what
// is dropped **and** has a way to. It reads that off the code: a call
// into `lib/` is followed into its body, through the parameters, fields and
// local functions it goes through, until it meets a `catch`, a `guarded`, or
// something that can throw. A call to anything else can fail unless
// [_cannotFail] says otherwise, so the unknown lands on the counted side.
//
// What it cannot see:
//
//  * A failure that is not a future's. `jsonDecode(text)` or `find()!` fails
//    the `async` body it is in, but any call can throw and none says so. In a
//    body that is not `async` it reaches the caller, a different defect.
//  * A `timeout` that runs out, which is a `TimeoutException` of its own.
//  * Which override runs. The declaration the call names is the one it reads.
//  * What a `catch` is worth. One for a type in [_broadTypes] counts as having
//    dealt with everything, whatever it does then.
//  * A function in a list, a map or a record of `void` ones: `[_paste]`. An
//    arrow in one is seen.
//  * An `async` body's own dropped futures, and `unawaited(...)`. Those are
//    `unawaited_futures` and `unawaited_budget_test.dart`.
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';

import 'ratchet.dart';

/// Calls outside `lib/` whose future does not fail, as `package Class.name`.
const Set<String> _cannotFail = {
  // Complete with what the page or the dialog was closed with. What they throw
  // they throw on the spot, for a context without a Navigator.
  'package:flutter showDialog',
  'package:flutter showMenu',
  'package:flutter showModalBottomSheet',
  'package:flutter Navigator.maybePop',
  'package:flutter NavigatorState.maybePop',
  'package:flutter NavigatorState.push',
  'package:flutter NavigatorState.pushReplacement',
  'package:flutter Route.popped',
  // A TickerFuture completes or stays open; only its `orCancel` fails.
  'package:flutter AnimationController.animateTo',
  'package:flutter AnimationController.forward',
  'package:flutter AnimationController.repeat',
  'package:flutter AnimationController.reverse',
  'package:flutter DraggableScrollableController.animateTo',
  'package:flutter PageController.animateToPage',
  'package:flutter ScrollController.animateTo',
  'package:flutter Ticker.start',
  // Sent on a channel that need not be there: null where nothing vibrates.
  'package:flutter HapticFeedback.selectionClick',
  // Hands back what the map held, whose failure is with whoever was given it.
  'dart:core Map.remove',
  // Fail only when an `onCancel` does, and that belongs to the stream's owner.
  'dart:async StreamController.close',
  'dart:async StreamSubscription.cancel',
  // Cancels a subscription and closes a controller, both its own.
  'package:flipperlib DfuDetector.dispose',
  // Completes once a cancelled read has left the queue, and never otherwise.
  'package:flipperlib FlipperReadCancelledException.drained',
  // Written for the native SDK's copy of the scope; the Dart one is done first.
  'package:sentry Scope.setContexts',
};

/// Calls outside `lib/` that fail only as the functions they are given do.
const Set<String> _passesOn = {
  'dart:async Future.any',
  'dart:async Future.wait',
  'dart:async runZoned',
  'package:flipperlib FlipperClient.runTask',
  'package:flipperlib FlipperSessionBinding.run',
};

/// Parameters outside `lib/` that ask for a function that returns a future, and
/// then drop it as a `void` callback would.
const Set<String> _drops = {'package:flutter RefreshIndicator.onRefresh'};

/// What a `catch` has to name to count as having dealt with a failure:
/// everything, or the two that platform channels and files fail with.
const Set<String> _broadTypes = {
  'Object',
  'PlatformException',
  'FileSystemException',
};

/// A future nobody holds.
class DroppedFuture {
  DroppedFuture._(this.path, this.line, this.within, this.text, this._ways);

  final String path;
  final int line;

  /// The function outside of any class it is dropped in; empty in a class.
  final String within;

  /// The dropped expression, shortened.
  final String text;

  final List<_Way> _ways;

  /// How it can fail, as the calls that lead there; null when it cannot.
  late final String? failure;

  @override
  String toString() => '$path:$line  $text\n        $failure';
}

/// Every future dropped in [files], given relative to the project.
///
/// [extra] holds sources by the path they should be read at, for files that
/// are not on disk. They are searched along with the rest.
///
/// Slow for a test - it resolves every type in the project, about half a
/// minute - so a file asks once and keeps the answer.
Future<List<DroppedFuture>> findDroppedFutures(
  List<String> files, {
  Map<String, String> extra = const {},
}) async {
  final disk = PhysicalResourceProvider.INSTANCE;
  final paths = disk.pathContext;
  String absolute(String path) =>
      paths.normalize(paths.join(Directory.current.path, path));

  final sources = OverlayResourceProvider(disk);
  extra.forEach((path, content) {
    sources.setOverlay(absolute(path), content: content, modificationStamp: 0);
  });
  final contexts = AnalysisContextCollection(
    includedPaths: [absolute('lib')],
    resourceProvider: sources,
    sdkPath: _dartSdk(),
  );

  final code = _Code();
  Future<void> read(String path) async {
    final file = absolute(path);
    final session = contexts.contextFor(file).currentSession;
    final unit = await session.getResolvedUnit(file);
    if (unit is! ResolvedUnitResult) {
      throw StateError('$path could not be resolved: $unit');
    }
    unit.unit.accept(_Reader(code, path, unit));
  }

  // Asked for together: a file and its parts are then resolved once, and not
  // all of them again for each.
  await Future.wait([...files, ...extra.keys].map(read));
  for (final future in code.dropped) {
    future.failure = code._firstFailure(future._ways, const [], const {});
  }
  return code.dropped;
}

/// The Dart SDK of the Flutter this project is resolved with.
///
/// Said out loud because the analyzer looks for it beside the running program,
/// and here that is `flutter_tester`.
String _dartSdk() {
  final config = File('.dart_tool/package_config.json').readAsStringSync();
  final packages = (jsonDecode(config) as Map)['packages'] as List;
  final flutter = packages.cast<Map>().singleWhere(
    (package) => package['name'] == 'flutter',
  );
  final root = Directory.fromUri(Uri.parse(flutter['rootUri'] as String));
  return PhysicalResourceProvider.INSTANCE.pathContext.normalize(
    '${root.path}/../../bin/cache/dart-sdk',
  );
}

/// One way a future can fail: something called while it was being made.
class _Way {
  _Way(this.callee, this.text, [this.arguments = const {}]);

  /// What to follow; null when this is itself the failure, as a `throw` is.
  final Element? callee;
  final String text;

  /// How what was passed for each parameter of [callee] can fail.
  final Map<Element, List<_Way>> arguments;
}

/// What the calls so far were given, by parameter.
typedef _Given = Map<Element, _Passed>;

/// How an argument can fail, and where it was passed: the calls that led there
/// and what those were given, which is what it is to be read with.
class _Passed {
  _Passed(this.ways, this.path, this.given);

  final List<_Way> ways;
  final List<Element> path;
  final _Given given;
}

/// What was read out of all the files.
class _Code {
  final List<DroppedFuture> dropped = [];

  /// How a function can fail, or a variable that holds a function or a future.
  /// A variable collects everything that is ever put into it, and a parameter
  /// everything that is passed for it: the answer for one that is used where
  /// the call that passed it is no longer known, as in a function inside.
  final Map<Element, List<_Way>> _known = {};

  void add(Element? element, List<_Way> ways) {
    if (element != null) _known.putIfAbsent(element, () => []).addAll(ways);
  }

  String? _firstFailure(List<_Way> ways, List<Element> path, _Given given) {
    for (final way in ways) {
      if (_failure(way, path, given) case final failure?) return failure;
    }
    return null;
  }

  String? _failure(_Way way, List<Element> path, _Given given) {
    final callee = way.callee;
    if (callee == null) return way.text;
    if (given[callee] case final passed?) {
      return _firstFailure(passed.ways, passed.path, passed.given);
    }
    final name = _qualifiedName(callee);
    if (_cannotFail.contains(name)) return null;
    if (_passesOn.contains(name)) {
      return _firstFailure(
        [for (final ways in way.arguments.values) ...ways],
        path,
        given,
      );
    }
    final body = _known[callee];
    if (body == null) {
      // Optional, and nobody passes it.
      if (callee is FormalParameterElement && callee.isOptional) return null;
      // Nobody completes it with an error.
      if (callee is VariableElement &&
          callee.type.element?.name == 'Completer') {
        return null;
      }
      return name;
    }
    // Calls itself: whatever else it does is being looked at already.
    if (path.contains(callee)) return null;
    final failure = _firstFailure(
      body,
      [...path, callee],
      {
        // Still in force inside a function that is declared in this one.
        ...given,
        for (final MapEntry(:key, :value) in way.arguments.entries)
          key: _Passed(value, path, given),
      },
    );
    return failure == null ? null : '${callee.name} > $failure';
  }
}

String _qualifiedName(Element element) {
  final library = element.library?.uri.toString().split('/').first;
  final around = element.enclosingElement;
  // A parameter of a constructor is named by its class.
  final owner = around is ConstructorElement ? around.enclosingElement : around;
  return '$library ${owner is InstanceElement ? '${owner.name}.' : ''}'
      '${element.name}';
}

/// What [element] is followed by: for the getter or setter of a variable, the
/// variable, and for a member of a generic class, its declaration.
Element? _followed(Element? element) => switch (element) {
  PropertyAccessorElement(isOriginVariable: true) => element.variable,
  _ => element,
}?.baseElement;

bool _isFuture(DartType? type) =>
    type is InterfaceType &&
    (type.isDartAsyncFutureOr ||
        type.isDartAsyncFuture ||
        type.allSupertypes.any((supertype) => supertype.isDartAsyncFuture));

/// Whether [type] is a list, a set or the like, and what [holds] says of what
/// is in it.
bool _isIterable(DartType? type, [bool Function(DartType)? holds]) =>
    type is InterfaceType &&
    [type, ...type.allSupertypes].any(
      (type) =>
          type.isDartCoreIterable &&
          (holds?.call(type.typeArguments.single) ?? true),
    );

bool _holdsFutures(DartType? type) => _isIterable(type, _isFuture);

/// Whether something of [type] is a future, holds some, or is a function that
/// can return one.
bool _canHoldFailure(DartType? type) =>
    _isFuture(type) ||
    _holdsFutures(type) ||
    type is FunctionType && type.returnType is! VoidType;

String _short(AstNode node) {
  final text = node.toSource().replaceAll(RegExp(r'\s+'), ' ');
  return text.length > 70 ? '${text.substring(0, 70)}…' : text;
}

/// How what [arguments] hold can fail, whichever of them it is.
List<_Way> _waysOfAll(ArgumentList arguments) => [
  for (final argument in arguments.arguments)
    ..._waysOf(argument.argumentExpression),
];

/// How a future in a list can fail.
List<_Way> _waysOfElement(CollectionElement element) => switch (element) {
  Expression() => _waysOf(element),
  ForElement(:final body) => _waysOfElement(body),
  IfElement(:final thenElement, :final elseElement) => [
    ..._waysOfElement(thenElement),
    if (elseElement != null) ..._waysOfElement(elseElement),
  ],
  SpreadElement(:final expression) => _waysOf(expression),
  _ => [_Way(null, _short(element))],
};

/// How [expression] can fail: the future it is, any of those it holds, or the
/// one a function it is would return.
List<_Way> _waysOf(Expression expression) {
  final e = expression.unParenthesized;
  switch (e) {
    case ConditionalExpression():
      return [..._waysOf(e.thenExpression), ..._waysOf(e.elseExpression)];
    case BinaryExpression(operator: Token(lexeme: '??')):
      return [..._waysOf(e.leftOperand), ..._waysOf(e.rightOperand)];
    case SwitchExpression():
      return [for (final branch in e.cases) ..._waysOf(branch.expression)];
    case ListLiteral(:final elements):
      return [for (final element in elements) ..._waysOfElement(element)];
    case CascadeExpression():
      return _waysOf(e.target);
    case AwaitExpression():
      return _waysOf(e.expression);
    case AssignmentExpression():
      return _waysOf(e.rightHandSide);
    case FunctionExpression():
      return _waysOfBody(e.body);
    default:
      if (!_canHoldFailure(e.staticType)) return const [];
  }
  switch (e) {
    case MethodInvocation(:final target, :final argumentList):
      final name = e.methodName.name;
      final onFuture = _isFuture(target?.staticType);
      if (onFuture && _isHandled(name, argumentList)) return const [];
      // `load().then(show)`, or `files.map(load).toList()`.
      if (onFuture ||
          _holdsFutures(e.staticType) && _isIterable(target?.staticType)) {
        return [..._waysOf(target!), ..._waysOfAll(argumentList)];
      }
      return [
        _Way(
          // `onSave.call()` is a call of `onSave`.
          target?.staticType is FunctionType && name == 'call'
              ? _elementOf(target!)
              : _followed(e.methodName.element),
          _short(e),
          _passedTo(argumentList),
        ),
      ];
    case FunctionExpressionInvocation(:final function, :final argumentList):
      return [_Way(_elementOf(function), _short(e), _passedTo(argumentList))];
    case IndexExpression(:final target?):
      return [_Way(_elementOf(target), _short(e))];
    case InstanceCreationExpression(:final constructorName, :final argumentList)
        when constructorName.type.element?.name == 'Future':
      // `Future.value(x)` and `Future.delayed(duration)`; with a function to
      // run, whatever that does.
      return [
        ..._waysOfAll(argumentList),
        if (constructorName.name?.name == 'error') _Way(null, _short(e)),
      ];
    default:
      // `gate.future` fails as `gate` does.
      final gate = switch (e) {
        PropertyAccess(:final realTarget) => realTarget,
        PrefixedIdentifier(:final prefix) => prefix,
        _ => null,
      };
      return [_Way(_elementOf(_isCompleter(gate) ? gate! : e), _short(e))];
  }
}

/// The variable or function [e] names.
Element? _elementOf(Expression e) => _followed(switch (e.unParenthesized) {
  Identifier(:final element) => element,
  PropertyAccess(:final propertyName) => propertyName.element,
  PostfixExpression(:final operand) => _elementOf(operand),
  _ => null,
});

bool _isCompleter(Expression? e) => e?.staticType?.element?.name == 'Completer';

/// Whether calling [name] on a future says what happens when it fails, however
/// it does.
bool _isHandled(String name, ArgumentList arguments) => switch (name) {
  'catchError' || 'onError' => namedArgument(arguments, 'test') == null,
  'then' => namedArgument(arguments, 'onError') != null,
  _ => false,
};

Map<Element, List<_Way>> _passedTo(ArgumentList arguments) => {
  for (final argument in arguments.arguments)
    ?argument.correspondingParameter?.baseElement: _waysOf(
      argument.argumentExpression,
    ),
};

List<_Way> _waysOfBody(FunctionBody body) {
  final reader = _BodyReader(isAsync: body.isAsynchronous);
  if (body is ExpressionFunctionBody && body.expression is! AwaitExpression) {
    reader.ways.addAll(_waysOf(body.expression));
  }
  body.accept(reader);
  return reader.ways;
}

/// Collects what a body awaits, returns and throws where nothing catches it.
class _BodyReader extends RecursiveAstVisitor<void> {
  _BodyReader({required this.isAsync});

  final bool isAsync;
  final List<_Way> ways = [];

  /// A function inside this one fails when it is called, not here.
  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitTryStatement(TryStatement node) {
    if (!node.catchClauses.any(_dealsWithIt)) node.body.accept(this);
    for (final clause in node.catchClauses) {
      clause.accept(this);
    }
    node.finallyBlock?.accept(this);
  }

  /// Whether nothing gets past [clause]. One that ends in `rethrow` passes
  /// everything on; one that does under an `if` has chosen what to let by.
  static bool _dealsWithIt(CatchClause clause) {
    final type = clause.exceptionType?.toSource().split('.').last;
    return (type == null || _broadTypes.contains(type)) &&
        !clause.body.statements.any(
          (statement) =>
              statement is ExpressionStatement &&
              statement.expression is RethrowExpression,
        );
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    ways.addAll(_waysOf(node.expression));
    super.visitAwaitExpression(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final value = node.expression;
    if (value != null && value is! AwaitExpression) {
      ways.addAll(_waysOf(value));
    }
    super.visitReturnStatement(node);
  }

  @override
  void visitThrowExpression(ThrowExpression node) {
    if (isAsync) ways.add(_Way(null, _short(node)));
    super.visitThrowExpression(node);
  }

  /// `Error.throwWithStackTrace(...)`, or a function of ours that only throws.
  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (isAsync && node.staticType is NeverType) {
      ways.add(_Way(null, _short(node)));
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    if (node.awaitKeyword != null) ways.add(_Way(null, 'await for'));
    super.visitForStatement(node);
  }
}

/// Reads one file into a [_Code].
class _Reader extends RecursiveAstVisitor<void> {
  _Reader(this._code, this._path, this._unit);

  final _Code _code;
  final String _path;
  final ResolvedUnitResult _unit;

  void _drop(AstNode at, List<_Way> ways) => _code.dropped.add(
    DroppedFuture._(
      _path,
      _unit.lineInfo.getLocation(at.offset).lineNumber,
      switch (at.thisOrAncestorMatching((n) => n.parent is CompilationUnit)) {
        FunctionDeclaration(:final name) => name.lexeme,
        _ => '',
      },
      _short(at),
      ways,
    ),
  );

  /// Remembers that [value] is put into [element].
  void _keep(Element? element, Expression? value) {
    final type = value?.staticType;
    if (value == null || !_canHoldFailure(type)) return;
    _code.add(_followed(element), _waysOf(value));
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final element = node.declaredFragment?.element;
    if (node.body is! EmptyFunctionBody) {
      _code.add(element?.baseElement, _waysOfBody(node.body));
    }
    _checkBody(node.body, element?.returnType);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _code.add(
      node.declaredFragment?.element.baseElement,
      _waysOfBody(node.functionExpression.body),
    );
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    _checkBody(node.body, node.declaredFragment?.element.returnType);
    super.visitFunctionExpression(node);
  }

  @override
  void visitConstructorFieldInitializer(ConstructorFieldInitializer node) {
    final field = node.fieldName.element;
    _keep(field, node.expression);
    _checkCallback(node.expression, field is FieldElement ? field.type : null);
    super.visitConstructorFieldInitializer(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final element = node.declaredFragment?.element;
    _keep(element, node.initializer);
    _checkCallback(node.initializer, element?.type);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final to = node.leftHandSide;
    _keep(
      // `_running[key] = future` is kept with `_running`.
      to is IndexExpression && to.target != null
          ? _elementOf(to.target!)
          : node.writeElement,
      node.rightHandSide,
    );
    _checkCallback(node.rightHandSide, node.writeType);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitFormalParameterDefaultClause(FormalParameterDefaultClause node) {
    if (node.parent case final FormalParameter parameter) {
      _keep(parameter.declaredFragment?.element, node.value);
    }
    super.visitFormalParameterDefaultClause(node);
  }

  @override
  void visitArgumentList(ArgumentList node) {
    for (final argument in node.arguments) {
      final parameter = argument.correspondingParameter;
      _keep(
        parameter is FieldFormalParameterElement ? parameter.field : parameter,
        argument.argumentExpression,
      );
      if (parameter != null && _drops.contains(_qualifiedName(parameter))) {
        final given = argument.argumentExpression;
        _drop(given, _waysOf(given));
      } else {
        _checkCallback(argument.argumentExpression, parameter?.type);
      }
    }
    super.visitArgumentList(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.realTarget;
    final name = node.methodName.name;
    if (target != null && name == 'completeError' && _isCompleter(target)) {
      _code.add(_elementOf(target), [_Way(null, _short(node))]);
    }
    // `running.add(load())` is kept with `running`.
    if (target != null &&
        _holdsFutures(target.staticType) &&
        const {'add', 'addAll'}.contains(name)) {
      _code.add(_elementOf(target), _waysOfAll(node.argumentList));
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitExpressionStatement(ExpressionStatement node) {
    if (!_isInAsync(node)) _checkDropped(node.expression);
    super.visitExpressionStatement(node);
  }

  @override
  void visitCascadeExpression(CascadeExpression node) {
    if (!_isInAsync(node)) node.cascadeSections.forEach(_checkDropped);
    super.visitCascadeExpression(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    if (!_isInAsync(node)) {
      _checkReturned(node.expression, switch (_bodyAround(node)?.parent) {
        FunctionExpression(:final declaredFragment?) =>
          declaredFragment.element.returnType,
        MethodDeclaration(:final declaredFragment?) =>
          declaredFragment.element.returnType,
        _ => null,
      });
    }
    super.visitReturnStatement(node);
  }

  static FunctionBody? _bodyAround(AstNode node) =>
      node.thisOrAncestorOfType<FunctionBody>();

  static bool _isInAsync(AstNode node) =>
      _bodyAround(node)?.isAsynchronous ?? false;

  /// Records what a function with [body] drops by returning it.
  void _checkBody(FunctionBody body, DartType? returns) {
    if (body.isAsynchronous) {
      if (returns is VoidType) _drop(body, _waysOfBody(body));
    } else if (body is ExpressionFunctionBody) {
      _checkReturned(body.expression, returns);
    }
  }

  void _checkReturned(Expression? value, DartType? returns) =>
      returns is VoidType && value != null
      ? _checkDropped(value)
      : _checkCallback(value, returns);

  /// Records [value], which nobody looks at, when it is a future.
  void _checkDropped(Expression value) {
    if (_isFuture(value.staticType) && value is! AssignmentExpression) {
      _drop(value, _waysOf(value));
    }
  }

  /// Records [value] when it makes a future and [wanted] returns `void`. An
  /// arrow does not: it takes the type that is wanted, and [_checkBody] has it.
  void _checkCallback(Expression? value, DartType? wanted) {
    if (wanted is! FunctionType || wanted.returnType is! VoidType) return;
    switch (value?.unParenthesized) {
      case ConditionalExpression(:final thenExpression, :final elseExpression):
        _checkCallback(thenExpression, wanted);
        _checkCallback(elseExpression, wanted);
      case SwitchExpression(:final cases):
        for (final branch in cases) {
          _checkCallback(branch.expression, wanted);
        }
      case Expression(:final FunctionType staticType) && final value
          when _isFuture(staticType.returnType):
        _drop(value, _waysOf(value));
    }
  }
}
