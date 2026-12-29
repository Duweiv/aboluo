import '../services/weeks.dart';
import 'course.dart';

enum CourseExceptionKind {
  move('调课'),
  cancel('停课'),
  makeup('补课');

  const CourseExceptionKind(this.label);
  final String label;
}

/// 原始课次由课程和原周次唯一确定。调课、停课替换该课次，补课单独增加一节。
class CourseException {
  const CourseException({
    this.id = 0,
    required this.courseId,
    required this.sourceWeek,
    required this.kind,
    this.targetWeek,
    this.weekday,
    this.startPeriod,
    this.endPeriod,
    this.location,
  });

  final int id;
  final int courseId;
  final int sourceWeek;
  final CourseExceptionKind kind;
  final int? targetWeek;
  final int? weekday;
  final int? startPeriod;
  final int? endPeriod;

  /// null 表示沿用整门课的地点。
  final String? location;

  void validate(Course course) {
    if (course.id != courseId || courseId <= 0 || id < 0) {
      throw const FormatException('找不到对应课程');
    }
    if (sourceWeek < 1 ||
        sourceWeek > kMaxWeek ||
        !course.weeksSpec.weeks.contains(sourceWeek)) {
      throw const FormatException('原周次没有这门课，请检查课程的开课周次');
    }
    if (kind == CourseExceptionKind.cancel) {
      if (targetWeek != null ||
          weekday != null ||
          startPeriod != null ||
          endPeriod != null ||
          location != null) {
        throw const FormatException('停课无需填写新安排');
      }
      return;
    }
    if (targetWeek == null ||
        targetWeek! < 1 ||
        targetWeek! > kMaxWeek ||
        weekday == null ||
        weekday! < 1 ||
        weekday! > 7) {
      throw const FormatException('请选择有效的目标周次和星期');
    }
    if (startPeriod == null ||
        startPeriod! < 1 ||
        endPeriod == null ||
        endPeriod! < startPeriod!) {
      throw const FormatException('请检查起止节次');
    }
    if (kind == CourseExceptionKind.move &&
        sourceWeek == targetWeek &&
        course.weekday == weekday &&
        course.startPeriod == startPeriod &&
        course.endPeriod == endPeriod &&
        (location ?? course.location ?? '').trim() ==
            (course.location ?? '').trim()) {
      throw const FormatException('请调整时间或教室');
    }
  }

  factory CourseException.fromJson(Map<String, dynamic> json) =>
      CourseException(
        id: json['id'] as int,
        courseId: json['course_id'] as int,
        sourceWeek: json['source_week'] as int,
        kind: CourseExceptionKind.values.byName(json['kind'] as String),
        targetWeek: json['target_week'] as int?,
        weekday: json['weekday'] as int?,
        startPeriod: json['start_period'] as int?,
        endPeriod: json['end_period'] as int?,
        location: json['location'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'course_id': courseId,
        'source_week': sourceWeek,
        'kind': kind.name,
        'target_week': targetWeek,
        'weekday': weekday,
        'start_period': startPeriod,
        'end_period': endPeriod,
        'location': location,
      };
}
