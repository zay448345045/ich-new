import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ichino/config/strings.dart';
import 'package:ichino/services/api_service.dart';
import 'package:ichino/services/title_api_service.dart';
import 'package:ichino/widgets/step_progress.dart';

/// 对齐 Eaquira `sdgb/chime.py` / `sdgb/ticket.py` 之后的行为：纯逻辑 + 渲染，
/// 不发任何请求。
void main() {
  const payload = 'A63E01C304710072610022219460000000000000000000000000000000000000';
  const qrString = 'SGWCMAID261002221946$payload';

  group('chime：qrCode 取末尾 64 位', () {
    test('标准 84 串的末尾 64 位就是原载荷', () {
      expect(ApiService.qrPayload(qrString), payload);
      expect(ApiService.extractQRCode(qrString), payload);
    });

    test('输入带前后空白也按末尾 64 位截取', () {
      expect(ApiService.qrPayload('  $qrString  '), payload);
    });
  });

  group('chime：签名时间戳取 Asia/Tokyo', () {
    test('东京比 UTC 快 9 小时', () {
      expect(
        ApiService.formatTokyoTimestamp(DateTime.utc(2026, 10, 2, 13, 19, 46)),
        '261002221946',
      );
      // 跨年跨日也要进位。
      expect(
        ApiService.formatTokyoTimestamp(DateTime.utc(2025, 12, 31, 15, 0, 1)),
        '260101000001',
      );
    });

    test('东京墙上时间 = UTC+9，与本地 DateTime 字段无关', () {
      expect(
        ApiService.formatTokyoTimestamp(
          DateTime.utc(2026, 10, 2, 13, 19, 46),
        ),
        // 手工写下 JST 的墙上时间，用本地格式化器渲染，结果应当一致。
        ApiService.formatTimestamp(DateTime(2026, 10, 2, 22, 19, 46)),
      );
    });

    test('同一时刻改用本地时区表示，输出不变', () {
      final instant = DateTime.utc(2026, 10, 2, 13, 19, 46);
      expect(
        ApiService.formatTokyoTimestamp(instant.toLocal()),
        ApiService.formatTokyoTimestamp(instant),
      );
    });
  });

  group('chime：请求体必须带 titlekey', () {
    test('titlekey 固定 SDGB', () {
      // 实测：缺这个字段服务器回 errorID=54，非 SDGB 回 errorID=57。
      expect(ApiService.titleKey, 'SDGB');
      expect(ApiService.titleKey, isNot(ApiService.titleKey.toLowerCase()));
    });

    test('错误码文案覆盖 1 / 54 / 57', () {
      expect(describeAimedbError(1), contains('已过期或已被使用'));
      expect(describeAimedbError(54), contains('titlekey'));
      expect(describeAimedbError(57), contains('titlekey'));
      expect(describeAimedbError(9999), contains('9999'));
    });
  });

  group('ticket：UserLoginApi 的 returnCode 判定', () {
    test('106 单独提示 chime 校验失败', () {
      expect(userLoginChimeFailedCode, 106);
      expect(
        () => TitleApiService.ensureUserLoginSucceeded(const {
          'returnCode': 106,
        }),
        throwsA(
          isA<TitleApiException>().having(
            (e) => e.message,
            'message',
            AppStrings.userLoginChimeFailed,
          ),
        ),
      );
    });

    test('returnCode=1 放行', () {
      TitleApiService.ensureUserLoginSucceeded(const {'returnCode': 1});
    });

    test('其它码保留原始文案，缺字段按 -1 处理', () {
      expect(
        () => TitleApiService.ensureUserLoginSucceeded(const {
          'returnCode': 42,
        }),
        throwsA(
          isA<TitleApiException>().having(
            (e) => e.message,
            'message',
            'UserLoginApi returnCode=42',
          ),
        ),
      );
      expect(
        () => TitleApiService.ensureUserLoginSucceeded(const {}),
        throwsA(
          isA<TitleApiException>().having(
            (e) => e.message,
            'message',
            'UserLoginApi returnCode=-1',
          ),
        ),
      );
    });
  });

  group('ticket：进度卡把红叉打在实际失败的阶段', () {
    const steps = [
      (RiskStep.fetchData, '校验游戏会话'),
      (RiskStep.upload, '使用功能票'),
      (RiskStep.logout, '退出游戏'),
    ];

    Widget wrap(Widget child) =>
        MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

    testWidgets('会话校验挂掉时只有那一行是红叉', (tester) async {
      await tester.pumpWidget(
        wrap(
          const StepProgressCard(
            step: RiskStep.failed,
            failedStage: RiskStep.fetchData,
            steps: steps,
          ),
        ),
      );

      expect(find.byIcon(Icons.error), findsOneWidget);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.error)).color,
        Theme.of(tester.element(find.byType(StepProgressCard)))
            .colorScheme
            .error,
      );
      // 后面的发包阶段不应该被标成已完成。
      expect(find.byIcon(Icons.check_circle), findsNothing);
    });

    testWidgets('不传 failedStage 时保持旧渲染：不打红叉', (tester) async {
      await tester.pumpWidget(
        wrap(const StepProgressCard(step: RiskStep.failed, steps: steps)),
      );

      expect(find.byIcon(Icons.error), findsNothing);
    });
  });
}
