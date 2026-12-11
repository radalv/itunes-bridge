import 'package:intl/intl.dart';

final _int = NumberFormat.decimalPattern();
final _day = DateFormat.yMMMd();
final _dayTime = DateFormat.yMMMd().add_jm();
final _time = DateFormat.jms();

String fmtInt(int n) => _int.format(n);

String fmtDuration(int ms) {
  final s = (ms / 1000).round();
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  final ss = sec.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

String fmtBytes(int bytes) {
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

String fmtDay(DateTime? d) => d == null ? '' : _day.format(d.toLocal());
String fmtDayTime(DateTime? d) => d == null ? 'Never' : _dayTime.format(d.toLocal());
String fmtTime(DateTime? d) => d == null ? '' : _time.format(d.toLocal());
