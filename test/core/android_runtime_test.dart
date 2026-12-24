import 'dart:async';
import 'dart:convert';

import 'package:dclash_flutter/platform/core_rpc.dart';
import 'package:dclash_flutter/platform/core_runtime.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.cloudrift.dclash/service');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late AndroidCoreRuntime runtime;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) respond;

  Matcher fails(String code) =>
      throwsA(isA<CoreException>().having((e) => e.code, 'code', code));

  setUp(() {
    runtime = AndroidCoreRuntime();
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'shutdown') return true;
      return respond(call);
    });
  });
  tearDown(() async {
    await runtime.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'structured replies confirm each transition without runtime polls',
    () async {
      respond = (call) async => switch (call.method) {
        'syncState' => '',
        'start' => {'revision': call.arguments, 'started': true},
        'stop' => {'revision': call.arguments, 'stopped': true},
        _ => throw StateError(call.method),
      };
      await runtime.start({});
      runtime.cancelPendingStart();
      await runtime.stop();
      expect(calls.map((c) => c.method), ['syncState', 'start', 'stop']);
      expect(calls[2].arguments, greaterThan(calls[1].arguments as int));
    },
  );

  test(
    'preserves native errors and rejects stale or malformed acknowledgements',
    () async {
      Map<String, Object?> result = {};
      respond = (call) async => call.method == 'syncState'
          ? ''
          : {'revision': call.arguments, ...result};
      result = {'started': false, 'code': 'port_in_use', 'message': 'busy'};
      await expectLater(runtime.start({}), fails('port_in_use'));
      result = {'started': true, 'revision': -1};
      await expectLater(runtime.start({}), fails('android_start'));
      result = {'started': 'true'};
      await expectLater(runtime.start({}), fails('android_start'));
      result = {'stopped': false};
      await expectLater(runtime.stop(), fails('android_stop'));
      result = {'stopped': true};
      await runtime.stop();
      expect(calls.where((c) => c.method == 'getRunTime'), isEmpty);
    },
  );

  test('only a current user stop becomes a normal lifecycle event', () async {
    const core = MethodChannel('com.cloudrift.dclash/core');
    messenger.setMockMethodCallHandler(core, (call) async {
      final req = jsonDecode(call.arguments as String);
      return Uint8List.fromList(
        utf8.encode(jsonEncode({'id': req['id'], 'result': true})),
      );
    });
    addTearDown(() => messenger.setMockMethodCallHandler(core, null));
    int? revision;
    respond = (call) async {
      if (call.method == 'start') {
        revision = call.arguments as int;
        return {'revision': revision, 'started': true};
      }
      return call.method == 'getSdkInt' ? 36 : '';
    };
    await runtime.open('.', {});
    final events = <Map<String, dynamic>>[];
    final sub = runtime.events.listen(events.add);
    addTearDown(sub.cancel);
    Future<void> deliver(Map<String, Object?> details) =>
        messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('stopped', details),
          ),
          (_) {},
        );
    await runtime.start({});
    await deliver({'revision': -1, 'requested': true});
    await deliver({'revision': revision, 'requested': true});
    await deliver({'revision': revision, 'requested': true});
    await runtime.start({});
    await deliver({
      'revision': revision,
      'code': 'vpn_permission',
      'message': 'Revoked',
    });
    await Future<void>.delayed(Duration.zero);
    expect(events.map((e) => e['type']), ['stopped', 'crash']);
    expect(events.last['code'], 'vpn_permission');
  });

  for (final stage in ['syncState', 'start']) {
    test(
      'cancelling during $stage issues one stop and ignores late replies',
      () async {
        final entered = Completer<void>();
        final gate = Completer<Object?>();
        respond = (call) async {
          if (call.method == stage) {
            entered.complete();
            return gate.future;
          }
          if (call.method == 'stop') {
            return {'revision': call.arguments, 'stopped': true};
          }
          return '';
        };
        final pending = expectLater(runtime.start({}), fails('cancelled'));
        await entered.future;
        runtime.cancelPendingStart();
        await pending;
        await runtime.stop();
        gate.complete(stage == 'syncState' ? '' : true);
        await Future<void>.delayed(Duration.zero);
        expect(calls.map((c) => c.method), [
          'syncState',
          if (stage == 'start') 'start',
          'stop',
        ]);
      },
    );
  }

  test('legacy receipt requires runtime confirmation', () async {
    var running = false;
    respond = (call) async {
      if (call.method == 'syncState') return '';
      if (call.method == 'getRunTime') return running ? 42 : 0;
      running = call.method == 'start';
      return true;
    };
    await runtime.start({});
    await runtime.stop();
    expect(calls.where((c) => c.method == 'getRunTime'), hasLength(2));
  });
}
