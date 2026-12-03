import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../config/title_server_config.dart';
import 'aimedb_transport.dart';
import 'api_log.dart';

class LoginResult {
  final bool success;
  final int errorId;
  final int userId;
  final String token;

  /// 服务器拒绝登录时给用户的说明（含 errorID 的含义）。
  final String? message;

  const LoginResult({
    required this.success,
    required this.errorId,
    required this.userId,
    required this.token,
    this.message,
  });
}

/// aimedb 错误码 → 给用户看的说明。
///
/// 实测（对 `ai.sys-allnet.cn` 逐项对照）：
///   * `0`  成功，返回 `userID` + `token`；
///   * `1`  二维码无效 / 已失效 / 已被使用（同一张码只能换一次）；
///   * `54` 请求体缺 `titlekey`，或值为空 / 无法识别；
///   * `57` `titlekey` 有值但不被该服务器接受（如 SDGZ、小写、带空格）。
String describeAimedbError(int errorId) {
  switch (errorId) {
    case 1:
      return '登录被拒（errorID=1）：二维码无效、已过期或已被使用。'
          '同一张码只能换一次登录凭证，请重新生成二维码。';
    case 54:
      return '登录被拒（errorID=54）：请求里没有可识别的 titlekey。'
          '这是客户端拼包问题，不是二维码的问题。';
    case 57:
      return '登录被拒（errorID=57）：titlekey 不被服务器接受，'
          '本客户端应发 "SDGB"。';
    default:
      return '登录被拒（errorID=$errorId）';
  }
}

/// aimedb 扫码登录：二维码串（或二维码链接）→ userID + token。
///
/// 与 Eaquira `sdgb/chime.py` 的 `QRApi` 对齐（旧版 Astral `api/Chime.py` 同源）：
///   * 签名 key = SHA-256(完整 Keychip + 时间戳 + 签名盐)，大写 hex；
///     拼接里不含 qrCode，也不含 titlekey。
///   * 时间戳取 **东京时区**（`Asia/Tokyo`，UTC+9）的 `yymmddHHmmss`，
///     不跟设备本地时区走——服务器按日本时间校验这个值。
///   * `qrCode` 字段发二维码串**末尾 64 位**（`qr_code[-64:]`）。
///   * 请求体 `{chipID, openGameID, key, qrCode, timestamp, titlekey}` 六个字段。
///     `titlekey` 必须发 `"SDGB"` —— 缺字段、空串或长度不对都会回 errorID=54，
///     Eaquira `chime.py` 里没有这个字段是它的缺陷，不是协议要求。
///   * 请求头不带 Content-Type（实测带了也不影响，见 [describeAimedbError]）。
///   * chipID 用完整 Keychip（带连字符）；游戏服务器那边才用 11 位短值。
class ApiService {
  static const String _aimeHost = 'ai.sys-allnet.cn';
  static const String _aimePath = '/wc_aime/api/get_data';
  static const String _signKey = 'XcW5FW4cPArBXEk4vzKz3CIrMuA5EVVW';
  static const String _openGameId = 'MAID';
  static const String _userAgent = 'WC_AIME_LIB';

  /// 请求体的 `titlekey`。必须是 `SDGB`——缺失回 errorID=54，
  /// 非 SDGB（含小写、带空格）回 errorID=57。
  static const String titleKey = 'SDGB';

  static const String _qrPrefix = 'SGWC';
  static const String _qrGameId = 'MAID';

  /// SGWC(4) + MAID(4) + 时间戳(12)
  static const int _qrHeadLength = 20;
  static const int _qrTotalLength = 84;

  /// 请求体 `qrCode` 字段的长度：二维码串末尾 64 位。
  static const int _qrPayloadLength = 64;

  /// 东京时区固定偏移。中国不实行夏令时，日本也没有，用固定偏移即可，
  /// 不依赖 `timeZoneName` 之类的平台数据。
  static const Duration tokyoOffset = Duration(hours: 9);

  static final Uri _aimeUri = Uri.https(_aimeHost, _aimePath);

  final TitleServerConfig? _config;

  ApiService([this._config]);

  TitleServerConfig? get _cfg => _config ?? TitleServerConfigHolder().config;

  /// 任意输入 -> 标准 84 字符二维码串，格式不合预期时抛 [FormatException]。
  static String normalizeQr(String input) {
    var qr = input.trim();

    if (qr.startsWith('http://') || qr.startsWith('https://')) {
      final path = Uri.parse(qr).path;
      final match = RegExp(r'/qrcode/req/([^/]+)\.html').firstMatch(path);
      if (match == null) {
        throw FormatException('这个链接里取不出二维码数据：$qr');
      }
      qr = _qrPrefix + match.group(1)!;
    }

    if (qr.length != _qrTotalLength) {
      throw FormatException(
        '二维码长度应为 $_qrTotalLength 字符，实际 ${qr.length} 字符',
      );
    }
    if (!qr.startsWith(_qrPrefix)) {
      throw FormatException('二维码应当以 "$_qrPrefix" 开头');
    }
    if (qr.substring(4, 8) != _qrGameId) {
      throw FormatException('二维码里的 GameID 应当是 "$_qrGameId"');
    }
    final payload = qr.substring(_qrHeadLength);
    if (!RegExp(r'^[0-9A-F]+$').hasMatch(payload)) {
      throw FormatException('二维码载荷必须是大写十六进制');
    }
    return qr;
  }

  /// 请求体 `qrCode` 字段的值。
  ///
  /// Eaquira 写的是 `qr_code[-64:]`：标准 84 串去掉前 20 位正好是末尾 64 位，
  /// 换成非标准长度的输入也按「末尾 64 位」截取，行为与参考实现一致。
  static String qrPayload(String input) {
    final qr = normalizeQr(input);
    return qr.length > _qrPayloadLength
        ? qr.substring(qr.length - _qrPayloadLength)
        : qr;
  }

  /// 兼容旧调用点：84 串去掉前 20 位后的 64 位载荷。
  static String extractQRCode(String input) => qrPayload(input);

  /// 按传入 [now] 自身的时区字段格式化，`yymmddHHmmss`。
  ///
  /// 只是把 [DateTime] 原样排版，不做时区换算；aimedb 签名用的是
  /// [formatTokyoTimestamp]。
  static String formatTimestamp(DateTime now) => _formatYYMMDDHHMMSS(now);

  /// 东京时区的签名时间戳，`yymmddHHmmss`。
  ///
  /// 入参可以是任意时区的 [now]（内部先归到 UTC 再加 9 小时），
  /// 结果与设备所在时区无关。
  static String formatTokyoTimestamp(DateTime now) =>
      _formatYYMMDDHHMMSS(now.toUtc().add(tokyoOffset));

  static String _formatYYMMDDHHMMSS(DateTime dt) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(dt.year % 100)}${two(dt.month)}${two(dt.day)}'
        '${two(dt.hour)}${two(dt.minute)}${two(dt.second)}';
  }

  Future<LoginResult> login(String qrInput) async {
    final chipId = _cfg?.fullKeychipId ?? '';
    if (chipId.isEmpty) {
      throw const FormatException('设置里没有 Keychip，无法生成签名');
    }

    final qrCode = qrPayload(qrInput);
    final timestamp = formatTokyoTimestamp(DateTime.now());
    final key = sha256
        .convert(utf8.encode(chipId + timestamp + _signKey))
        .toString()
        .toUpperCase();

    // 与 Eaquira `QRApi` 的 param 对应，另加它漏掉的 `titlekey`：
    // 缺这个字段服务器回 errorID=54，识别不了是哪个 title 的请求。
    final bodyBytes = utf8.encode(
      jsonEncode({
        'chipID': chipId,
        'openGameID': _openGameId,
        'key': key,
        'qrCode': qrCode,
        'timestamp': timestamp,
        'titlekey': titleKey,
      }),
    );

    ApiLog.log('[login] POST https://$_aimeHost$_aimePath');
    ApiLog.log('[login] chipID=$chipId timestamp=$timestamp (Asia/Tokyo)');

    // 不带 Content-Type 沿用旧实现；实测带着也能登录成功，与错误码无关。
    // 传输层在 Windows 上走 WinHTTP，绕过服务器对 BoringSSL 指纹的拦截。
    final response = await AimedbTransport.post(
      _aimeUri,
      headers: const {'Connection': 'Keep-Alive', 'User-Agent': _userAgent},
      body: bodyBytes,
    ).timeout(const Duration(seconds: 25));

    ApiLog.log(
      '[login] HTTP ${response.statusCode}, ${response.bodyBytes.length} bytes',
    );

    final Map<String, dynamic> obj;
    try {
      obj = jsonDecode(response.body) as Map<String, dynamic>;
    } on Exception {
      final preview = response.body.trim();
      throw FormatException(
        'aimedb 的响应不是合法 JSON：'
        '${preview.length > 200 ? preview.substring(0, 200) : preview}',
      );
    }

    final errorId = (obj['errorID'] as num?)?.toInt() ?? -1;
    final userId = (obj['userID'] as num?)?.toInt() ?? -1;
    final token = obj['token'] as String? ?? '';

    if (errorId != 0) {
      return LoginResult(
        success: false,
        errorId: errorId,
        userId: userId,
        token: token,
        message: describeAimedbError(errorId),
      );
    }
    if (userId == -1 || token.isEmpty) {
      return LoginResult(
        success: false,
        errorId: errorId,
        userId: userId,
        token: token,
        message: '扫码登录没有拿到 userID/token'
            '（userID=$userId，token 长度 ${token.length}）',
      );
    }

    final tokenHead = token.length < 8 ? token : token.substring(0, 8);
    ApiLog.log('[login] 成功 userID=$userId token=$tokenHead...');
    return LoginResult(
      success: true,
      errorId: errorId,
      userId: userId,
      token: token,
    );
  }
}
