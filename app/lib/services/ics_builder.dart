/// ICS（iCalendar, RFC 5545）本地导出——移植自后端 `backend/app/services/ics.py`。
///
/// 只实现本项目需要的子集：VCALENDAR + VEVENT + VALARM。
///
/// 实现要点：
/// 1. 所有行以 CRLF 结尾；
/// 2. 单行超过 75 字节按 UTF-8 字符边界折行，续行以一个空格开头；
/// 3. 文本字段需转义 `\ ; ,` 与换行；
/// 4. 时间使用"本地浮动时间"（不带 Z、不带 TZID），配合 X-WR-TIMEZONE 提示客户端，
///    这样手机导入后不会因为时区转换把 08:00 变成别的时刻；
/// 5. 每条日程生成一个 VALARM，触发时间 = 开始时间 - 提前提醒分钟数。
library;

import 'dart:typed_data';

import '../models/schedule.dart';
import '../models/course_exception.dart';

const String kProdId = '-//ScheduleExtract//Chinese Schedule Extractor//CN';
const int _lineLimit = 75; // RFC 5545 规定每行不超过 75 个八位组
const String kTzName = 'Asia/Shanghai';

/// ICS 文本字段中的特殊字符转义。
String escapeText(String value) {
  return value
      .replaceAll('\\', '\\\\')
      .replaceAll(';', '\\;')
      .replaceAll(',', '\\,')
      .replaceAll('\r\n', '\\n')
      .replaceAll('\n', '\\n')
      .replaceAll('\r', '\\n');
}

/// 按 UTF-8 字节数折行（不切断多字节字符），返回可直接写入的行。
String foldLine(String line) {
  final encoded = utf8Bytes(line);
  if (encoded.length <= _lineLimit) return line;

  final chunks = <String>[];
  final current = StringBuffer();
  var currentBytes = 0;
  var limit = _lineLimit;
  for (final char in line.runes) {
    final charBytes = utf8Bytes(String.fromCharCode(char)).length;
    if (currentBytes + charBytes > limit) {
      chunks.add(current.toString());
      current.clear();
      currentBytes = 0;
      limit = _lineLimit - 1; // 续行开头有一个空格，占 1 字节
    }
    current.write(String.fromCharCode(char));
    currentBytes += charBytes;
  }
  if (current.isNotEmpty) chunks.add(current.toString());
  return chunks.join('\r\n ');
}

/// Dart 内置 `utf8.encode` 每次调用都会新建编码器，这里手动按 rune 计算字节数。
List<int> utf8Bytes(String value) {
  final bytes = <int>[];
  for (final rune in value.runes) {
    if (rune < 0x80) {
      bytes.add(rune);
    } else if (rune < 0x800) {
      bytes.add(0xC0 | (rune >> 6));
      bytes.add(0x80 | (rune & 0x3F));
    } else if (rune < 0x10000) {
      bytes.add(0xE0 | (rune >> 12));
      bytes.add(0x80 | ((rune >> 6) & 0x3F));
      bytes.add(0x80 | (rune & 0x3F));
    } else {
      bytes.add(0xF0 | (rune >> 18));
      bytes.add(0x80 | ((rune >> 12) & 0x3F));
      bytes.add(0x80 | ((rune >> 6) & 0x3F));
      bytes.add(0x80 | (rune & 0x3F));
    }
  }
  return bytes;
}

String _fmtLocal(DateTime moment) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${moment.year}${two(moment.month)}${two(moment.day)}T'
      '${two(moment.hour)}${two(moment.minute)}${two(moment.second)}';
}

/// UTC 时间格式：20251120T000000Z。
String _fmtUtc(DateTime moment) {
  final utc = moment.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${utc.year}${two(utc.month)}${two(utc.day)}T'
      '${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
}

/// 把分钟数转成 RFC 5545 的 DURATION 值，如 -PT30M / -P1D / -P1DT2H30M。
String _duration(int minutes) {
  final value = minutes < 0 ? 0 : minutes;
  final days = value ~/ (24 * 60);
  final remainder = value % (24 * 60);
  final hours = remainder ~/ 60;
  final mins = remainder % 60;
  final parts = <String>['-P'];
  if (days > 0) parts.add('${days}D');
  if (hours > 0 || mins > 0) {
    parts.add('T');
    if (hours > 0) parts.add('${hours}H');
    if (mins > 0) parts.add('${mins}M');
  }
  if (parts.length == 1) parts.add('T0M'); // 0 分钟
  return parts.join();
}

/// 稳定的 UID：同一条日程重复导出时不会在日历里产生重复项。
String _uid(Schedule schedule) {
  final week = schedule.courseSourceWeek;
  if (week != null) {
    final change = schedule.courseException;
    final key = change?.kind == CourseExceptionKind.makeup
        ? 'makeup-${change!.id}'
        : 'week-$week';
    return 'course-${-schedule.id}-$key@schedule-extract.local';
  }
  final created = schedule.createdAt;
  final stamp = created == null
      ? '0'
      : _fmtLocal(created).replaceAll('T', '').substring(0, 14);
  return 'schedule-${schedule.id}-$stamp@schedule-extract.local';
}

/// 构造单个 VEVENT 的所有内容行（未折行）。
List<String> _eventLines(Schedule schedule, DateTime now) {
  final label = schedule.type.label;
  final summary = schedule.title;
  final descriptionParts = <String>[
    if (schedule.location != null && schedule.location!.isNotEmpty)
      '地点：${schedule.location}',
    '类型：$label',
    if (schedule.notes != null && schedule.notes!.isNotEmpty) schedule.notes!,
  ];
  final description = descriptionParts.isEmpty ? label : descriptionParts.join('\n');

  final lines = <String>[
    'BEGIN:VEVENT',
    'UID:${_uid(schedule)}',
    'DTSTAMP:${_fmtUtc(now)}',
    'DTSTART:${_fmtLocal(schedule.startTime)}',
    'DTEND:${_fmtLocal(schedule.endTime)}',
    'SUMMARY:${escapeText(summary)}',
    'DESCRIPTION:${escapeText(description)}',
    'CATEGORIES:${escapeText(label)}',
    'STATUS:CONFIRMED',
    'TRANSP:OPAQUE',
    'SEQUENCE:0',
    if (schedule.createdAt != null) 'CREATED:${_fmtUtc(schedule.createdAt!)}',
    if (schedule.updatedAt != null) 'LAST-MODIFIED:${_fmtUtc(schedule.updatedAt!)}',
  ];
  if (schedule.location != null && schedule.location!.isNotEmpty) {
    lines.add('LOCATION:${escapeText(schedule.location!)}');
  }

  if (schedule.remindEnabled) {
    final trigger = _duration(schedule.remindMinutes);
    var alarmDesc = '提醒：$summary（$label）将在 ${schedule.remindMinutes} 分钟后开始';
    if (schedule.location != null && schedule.location!.isNotEmpty) {
      alarmDesc += '，地点：${schedule.location}';
    }
    lines.addAll([
      'BEGIN:VALARM',
      'ACTION:DISPLAY',
      'DESCRIPTION:${escapeText(alarmDesc)}',
      'TRIGGER:$trigger',
      'X-WR-ALARMUID:${_uid(schedule)}-alarm',
      'END:VALARM',
    ]);
  }

  lines.add('END:VEVENT');
  return lines;
}

/// 生成完整 ICS 文本（已折行，CRLF 分隔）。
String buildCalendar(
  List<Schedule> schedules, {
  String calendarName = '我的日程',
  DateTime? now,
}) {
  final generated = (now ?? DateTime.now()).toUtc();

  final lines = <String>[
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:$kProdId',
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
    'X-WR-CALNAME:${escapeText(calendarName)}',
    'X-WR-TIMEZONE:$kTzName',
    'X-WR-CALDESC:由文本日程提取系统导出的日程',
  ];

  for (final schedule in schedules) {
    lines.addAll(_eventLines(schedule, generated));
  }

  lines.add('END:VCALENDAR');
  return '${lines.map(foldLine).join('\r\n')}\r\n';
}

/// 导出为 UTF-8 字节串（写文件用）。
Uint8List buildCalendarBytes(
  List<Schedule> schedules, {
  String calendarName = '我的日程',
}) {
  return Uint8List.fromList(utf8Bytes(buildCalendar(schedules, calendarName: calendarName)));
}
