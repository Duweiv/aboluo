import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/extraction.dart';
import '../models/schedule.dart';

/// 统一的接口异常：把后端的 detail / 字段错误整理成一句可直接展示的中文
class ApiException implements Exception {
  ApiException(this.message, {this.statusCode, this.details = const []});

  final String message;
  final int? statusCode;
  final List<String> details;

  @override
  String toString() => message;
}

/// 日程分页结果
class SchedulesPage {
  const SchedulesPage({required this.items, required this.total});

  final List<Schedule> items;
  final int total;
}

/// 后端服务的元信息
class ServerMeta {
  const ServerMeta({
    required this.appName,
    required this.version,
    required this.tzName,
    required this.llmEnabled,
    required this.llmModel,
    this.termStartDate,
  });

  final String appName;
  final String version;
  final String tzName;
  final bool llmEnabled;
  final String? llmModel;

  /// 第 1 周起始日期（后端配置）；为 null 表示尚未配置，
  /// 此时任何"第 N 周 → 具体日期"的换算都必须显示【待确认】，不能自己补日期。
  final DateTime? termStartDate;

  factory ServerMeta.fromJson(Map<String, dynamic> json) => ServerMeta(
        appName: (json['app_name'] ?? '日程服务').toString(),
        version: (json['version'] ?? '').toString(),
        tzName: (json['tz_name'] ?? 'Asia/Shanghai').toString(),
        llmEnabled: json['llm_enabled'] as bool? ?? false,
        llmModel: json['llm_model'] as String?,
        termStartDate: json['term_start_date'] == null
            ? null
            : DateTime.tryParse(json['term_start_date'] as String),
      );
}

/// 应用级配置（目前只有"第 1 周起始日期"）
class AppSettings {
  const AppSettings({this.termStartDate, this.termStartConfigured = false});

  /// 第 1 周周一；null 表示未配置
  final DateTime? termStartDate;
  final bool termStartConfigured;

  bool get isConfigured => termStartDate != null;

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        termStartDate: json['term_start_date'] == null
            ? null
            : DateTime.tryParse(json['term_start_date'] as String),
        termStartConfigured: json['term_start_configured'] as bool? ?? false,
      );

  /// 后端只接受 `YYYY-MM-DD`
  static String toIsoDate(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';
}

/// FastAPI 后端的 Dart 客户端。
///
/// 所有方法都只做"发请求 + 拆 JSON"，业务状态由上层页面维护。
class ApiClient {
  ApiClient({required String baseUrl, http.Client? httpClient})
      : _baseUrl = normalizeBaseUrl(baseUrl),
        _http = httpClient ?? http.Client();

  String _baseUrl;
  final http.Client _http;

  String get baseUrl => _baseUrl;

  set baseUrl(String value) => _baseUrl = normalizeBaseUrl(value);

  /// 空间码：多人共用一个后端时用它区分"这是谁的日程"（与网页端 localStorage 里的一致）。
  /// 为空表示走 default 空间，兼容没配置过的老用户。
  String ownerKey = '';

  /// 统一构造请求头：写操作补 Content-Type，配置了空间码就带上 X-Owner-Key
  Map<String, String> _headers({bool json = false}) => <String, String>{
        if (json) 'Content-Type': 'application/json',
        if (ownerKey.trim().isNotEmpty) 'X-Owner-Key': ownerKey.trim(),
      };

  static const Duration _shortTimeout = Duration(seconds: 20);
  static const Duration _extractTimeout = Duration(seconds: 120);

  /// 允许用户只填 `192.168.1.10:8000`，这里补全协议并去掉结尾斜杠
  static String normalizeBaseUrl(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return value;
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      value = 'http://$value';
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  void close() => _http.close();

  Uri _uri(String path, [Map<String, String>? query]) {
    final uri = Uri.parse('$_baseUrl$path');
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: query);
  }

  /// 统一处理超时、网络错误与 JSON 解析
  Future<dynamic> _send(
    Future<http.Response> Function() run, {
    Duration timeout = _shortTimeout,
  }) async {
    try {
      final response = await run().timeout(timeout);
      return _decode(response);
    } on TimeoutException {
      throw ApiException('请求超时，请确认后端地址可访问');
    } on SocketException {
      throw ApiException('无法连接后端，请检查地址与网络（$_baseUrl）');
    } on http.ClientException catch (error) {
      throw ApiException('网络异常：${error.message}');
    } on HandshakeException {
      throw ApiException('HTTPS 握手失败，请确认后端地址');
    }
  }

  dynamic _decode(http.Response response) {
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    dynamic data;
    if (body.isNotEmpty) {
      try {
        data = jsonDecode(body);
      } on FormatException {
        data = null;
      }
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return data;
    }
    throw _errorFrom(response.statusCode, data);
  }

  /// 把 FastAPI 的三种错误体（字符串 detail / 列表 detail / 自定义 errors）整理成中文
  ApiException _errorFrom(int status, dynamic data) {
    var message = '请求失败（HTTP $status）';
    final details = <String>[];

    if (data is Map) {
      final detail = data['detail'];
      if (detail is String && detail.trim().isNotEmpty) {
        message = detail;
      } else if (detail is List) {
        for (final item in detail) {
          if (item is Map) {
            final loc = (item['loc'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e != 'body')
                .join('.');
            final msg = (item['msg'] ?? '').toString();
            details.add((loc == null || loc.isEmpty) ? msg : '$loc：$msg');
          } else {
            details.add(item.toString());
          }
        }
        if (details.isNotEmpty) message = details.join('；');
      }

      final errors = data['errors'];
      if (errors is List && errors.isNotEmpty) {
        details.clear();
        for (final item in errors) {
          if (item is Map) {
            final loc = (item['loc'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e != 'body')
                .join('.');
            final msg = (item['msg'] ?? '').toString();
            details.add((loc == null || loc.isEmpty) ? msg : '$loc：$msg');
          }
        }
        if (details.isNotEmpty) message = details.join('；');
      }
    }

    return ApiException(message, statusCode: status, details: details);
  }

  Map<String, dynamic> _asMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    throw ApiException('返回数据格式异常');
  }

  // ------------------------------------------------------------------ //
  // 基础信息
  // ------------------------------------------------------------------ //
  Future<ServerMeta> meta() async {
    final data = await _send(() => _http.get(_uri('/api/meta'), headers: _headers()));
    return ServerMeta.fromJson(_asMap(data));
  }

  /// 读取应用配置（第 1 周起始日期）
  Future<AppSettings> settings() async {
    final data = await _send(() => _http.get(_uri('/api/settings'), headers: _headers()));
    return AppSettings.fromJson(_asMap(data));
  }

  /// 更新第 1 周起始日期；传 null 表示清空（界面据此回到【待确认】）
  Future<AppSettings> updateTermStart(DateTime? value) async {
    final data = await _send(
      () => _http.put(
        _uri('/api/settings'),
        headers: _headers(json: true),
        body: jsonEncode({
          'term_start_date': value == null ? null : AppSettings.toIsoDate(value),
        }),
      ),
    );
    return AppSettings.fromJson(_asMap(data));
  }

  Future<bool> health() async {
    try {
      final data = await _send(() => _http.get(_uri('/api/health'), headers: _headers()));
      return _asMap(data)['status'] == 'ok';
    } on ApiException {
      return false;
    }
  }

  // ------------------------------------------------------------------ //
  // 日程 CRUD
  // ------------------------------------------------------------------ //
  Future<SchedulesPage> listSchedules({
    String? start,
    String? end,
    String? type,
    String? keyword,
    int limit = 1000,
    int offset = 0,
  }) async {
    final query = <String, String>{
      'limit': '$limit',
      'offset': '$offset',
      if (start != null && start.isNotEmpty) 'start': start,
      if (end != null && end.isNotEmpty) 'end': end,
      if (type != null && type.isNotEmpty) 'type': type,
      if (keyword != null && keyword.isNotEmpty) 'keyword': keyword,
    };
    final data = _asMap(await _send(() => _http.get(_uri('/api/schedules', query), headers: _headers())));
    final items = ((data['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(Schedule.fromJson)
        .toList();
    return SchedulesPage(items: items, total: (data['total'] as num?)?.toInt() ?? items.length);
  }

  Future<Schedule> createSchedule(Map<String, dynamic> payload) async {
    final data = await _send(
      () => _http.post(
        _uri('/api/schedules'),
        headers: _headers(json: true),
        body: jsonEncode(payload),
      ),
    );
    return Schedule.fromJson(_asMap(data));
  }

  Future<Schedule> updateSchedule(int id, Map<String, dynamic> payload) async {
    final data = await _send(
      () => _http.patch(
        _uri('/api/schedules/$id'),
        headers: _headers(json: true),
        body: jsonEncode(payload),
      ),
    );
    return Schedule.fromJson(_asMap(data));
  }

  Future<void> deleteSchedule(int id) async {
    await _send(() => _http.delete(_uri('/api/schedules/$id'), headers: _headers()));
  }

  Future<List<Schedule>> bulkCreate(List<Map<String, dynamic>> items) async {
    final data = await _send(
      () => _http.post(
        _uri('/api/schedules/bulk'),
        headers: _headers(json: true),
        body: jsonEncode({'items': items}),
      ),
    );
    final list = data is List ? data : const [];
    return list.whereType<Map<String, dynamic>>().map(Schedule.fromJson).toList();
  }

  Future<int> bulkDelete(List<int> ids) async {
    final data = await _send(
      () => _http.post(
        _uri('/api/schedules/bulk-delete'),
        headers: _headers(json: true),
        body: jsonEncode({'ids': ids}),
      ),
    );
    return (_asMap(data)['deleted'] as num?)?.toInt() ?? 0;
  }

  /// 提交前的服务端校验（与入库规则完全一致）
  Future<ValidationReport> validateSchedule(Map<String, dynamic> payload) async {
    final data = await _send(
      () => _http.post(
        _uri('/api/schedules/validate'),
        headers: _headers(json: true),
        body: jsonEncode(payload),
      ),
    );
    return ValidationReport.fromJson(_asMap(data));
  }

  // ------------------------------------------------------------------ //
  // 文本 / 文件提取
  // ------------------------------------------------------------------ //
  Future<ExtractionResult> extractText({
    required String text,
    bool save = false,
    String? defaultDate,
  }) async {
    final data = await _send(
      () => _http.post(
        _uri('/api/extract/text'),
        headers: _headers(json: true),
        body: jsonEncode({
          'text': text,
          'save': save,
          if (defaultDate != null && defaultDate.isNotEmpty) 'default_date': defaultDate,
        }),
      ),
      timeout: _extractTimeout,
    );
    return ExtractionResult.fromJson(_asMap(data));
  }

  Future<ExtractionResult> extractFile({
    required Uint8List bytes,
    required String filename,
    bool save = false,
    String? defaultDate,
  }) async {
    final data = await _send(
      () async {
        final request = http.MultipartRequest('POST', _uri('/api/extract/file'))
          ..headers.addAll(_headers())
          ..fields['save'] = save ? 'true' : 'false';
        if (defaultDate != null && defaultDate.isNotEmpty) {
          request.fields['default_date'] = defaultDate;
        }
        request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
        final streamed = await _http.send(request);
        return http.Response.fromStream(streamed);
      },
      timeout: _extractTimeout,
    );
    return ExtractionResult.fromJson(_asMap(data));
  }

  // ------------------------------------------------------------------ //
  // ICS 导出
  // ------------------------------------------------------------------ //
  Future<Uint8List> exportIcs({String calendarName = '我的日程'}) async {
    final uri = _uri('/api/schedules/export.ics', {'calendar_name': calendarName});
    final response = await _http.get(uri, headers: _headers()).timeout(_shortTimeout);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response.bodyBytes;
    }
    dynamic data;
    try {
      data = jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
    } on FormatException {
      data = null;
    }
    throw _errorFrom(response.statusCode, data);
  }
}