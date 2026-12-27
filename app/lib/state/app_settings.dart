import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/palette.dart';

/// Раскладка для одного ширинного класса: открыта ли верхняя панель и
/// закреплена ли (план UI: «сохраняется отдельно для каждого класса ширины»).
class ToolbarPrefs {
  const ToolbarPrefs({required this.open, required this.pinned});
  final bool open;
  final bool pinned;

  ToolbarPrefs copyWith({bool? open, bool? pinned}) =>
      ToolbarPrefs(open: open ?? this.open, pinned: pinned ?? this.pinned);

  static ToolbarPrefs defaults(WidthClass c) => switch (c) {
        // ≥ 1000 dp: по умолчанию открыта и закреплена, как в Fusion
        WidthClass.wide => const ToolbarPrefs(open: true, pinned: true),
        _ => const ToolbarPrefs(open: false, pinned: false),
      };
}

/// Настройки и состояние приложения, переживающие перезапуск (гайд 5.7).
/// Запись с дебаунсом 700 мс.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._prefs);

  static Future<AppSettings> load() async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      prefs = null; // тесты / платформа без хранилища
    }
    final s = AppSettings._(prefs);
    s._read();
    return s;
  }

  /// Для тестов.
  factory AppSettings.memory() => AppSettings._(null);

  final SharedPreferences? _prefs;
  Timer? _debounce;

  ThemeMode _themeMode = ThemeMode.system;
  bool? _lightModeManual; // null — авто
  bool _lightModeAuto = false;
  bool _stylusOnly = false;
  bool _autoExtrude = true;
  final Map<WidthClass, ToolbarPrefs> _toolbar = {};

  ThemeMode get themeMode => _themeMode;
  bool get lightMode => _lightModeManual ?? _lightModeAuto;
  bool? get lightModeManual => _lightModeManual;
  bool get stylusOnly => _stylusOnly;
  bool get autoExtrude => _autoExtrude;

  ToolbarPrefs toolbar(WidthClass c) => _toolbar[c] ?? ToolbarPrefs.defaults(c);

  void cycleTheme() {
    _themeMode = switch (_themeMode) {
      ThemeMode.system => ThemeMode.light,
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
    };
    _changed();
  }

  set themeMode(ThemeMode m) {
    _themeMode = m;
    _changed();
  }

  /// Ручной выбор лёгкого режима; null — вернуть автоопределение.
  set lightModeManual(bool? v) {
    _lightModeManual = v;
    _changed();
  }

  /// Результат замера при первом запуске.
  set lightModeAuto(bool v) {
    if (_lightModeAuto == v) return;
    _lightModeAuto = v;
    _changed();
  }

  set stylusOnly(bool v) {
    _stylusOnly = v;
    _changed();
  }

  set autoExtrude(bool v) {
    _autoExtrude = v;
    _changed();
  }

  void setToolbar(WidthClass c, ToolbarPrefs p) {
    _toolbar[c] = p;
    _changed();
  }

  bool get lightModeMeasured => _prefs?.getBool('lightModeMeasured') ?? false;
  // --- состояние проекта при выходе: режим, открытый чертёж, камера ---
  final Map<String, Map<String, Object?>> _views = {};

  /// Сохранённое состояние окна проекта (по пути файла) или null.
  Map<String, Object?>? viewState(String path) {
    final mem = _views[path];
    if (mem != null) return mem;
    final raw = _prefs?.getString('view:$path');
    if (raw == null) return null;
    try {
      return (jsonDecode(raw) as Map).cast<String, Object?>();
    } on Object {
      return null;
    }
  }

  void setViewState(String path, Map<String, Object?> v) {
    _views[path] = v;
    _prefs?.setString('view:$path', jsonEncode(v));
  }

  // --- произвольные данные (облако и т. п.) ---
  final Map<String, Object?> _json = {};

  Object? json(String key) {
    if (_json.containsKey(key)) return _json[key];
    final raw = _prefs?.getString('json:$key');
    if (raw == null) return null;
    try {
      return _json[key] = jsonDecode(raw);
    } on Object {
      return null;
    }
  }

  void setJson(String key, Object? value) {
    _json[key] = value;
    if (value == null) {
      _prefs?.remove('json:$key');
    } else {
      _prefs?.setString('json:$key', jsonEncode(value));
    }
    notifyListeners();
  }

  void markLightModeMeasured() => _prefs?.setBool('lightModeMeasured', true);

  void _changed() {
    notifyListeners();
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), _write);
  }

  void _read() {
    final raw = _prefs?.getString('settings');
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, Object?>;
      _themeMode = ThemeMode.values.byName(j['theme'] as String? ?? 'system');
      _lightModeManual = j['lightManual'] as bool?;
      _lightModeAuto = j['lightAuto'] as bool? ?? false;
      _stylusOnly = j['stylusOnly'] as bool? ?? false;
      _autoExtrude = j['autoExtrude'] as bool? ?? true;
      final tb = (j['toolbar'] as Map?) ?? const {};
      for (final e in tb.entries) {
        final v = e.value as Map;
        _toolbar[WidthClass.values.byName(e.key as String)] =
            ToolbarPrefs(open: v['open'] as bool, pinned: v['pinned'] as bool);
      }
    } catch (_) {
      // повреждённые настройки — остаёмся на умолчаниях
    }
  }

  void _write() {
    _prefs?.setString(
      'settings',
      jsonEncode({
        'theme': _themeMode.name,
        'lightManual': _lightModeManual,
        'lightAuto': _lightModeAuto,
        'stylusOnly': _stylusOnly,
        'autoExtrude': _autoExtrude,
        'toolbar': {
          for (final e in _toolbar.entries)
            e.key.name: {'open': e.value.open, 'pinned': e.value.pinned}
        },
      }),
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _write();
    super.dispose();
  }
}
