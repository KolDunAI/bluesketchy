import 'dart:math' as math;

/// Временный разбор выражений для мока и живой проверки полей.
///
/// Настоящий парсер с размерностями — в ядре (план ядра, «Параметры»).
/// Здесь: числа (точка или запятая), + − × ÷ ^, скобки, pi, функции
/// sin cos tan sqrt abs min max round floor ceil, единицы mm cm m in deg rad,
/// имена параметров. Значения длин — в мм, углов — в радианах.
class MiniExpr {
  MiniExpr(this.src, this.lookup);

  final String src;
  final double? Function(String name) lookup;
  int _i = 0;
  int _fnDepth = 0;

  static double evaluate(String src, double? Function(String) lookup) {
    final e = MiniExpr(src.replaceAll('×', '*').replaceAll('÷', '/').replaceAll('−', '-'), lookup);
    final v = e._expr();
    e._ws();
    if (e._i < e.src.length) {
      throw FormatException('Лишний символ «${e.src[e._i]}»');
    }
    return v;
  }

  void _ws() {
    while (_i < src.length && src[_i].trim().isEmpty) {
      _i++;
    }
  }

  bool _eat(String c) {
    _ws();
    if (_i < src.length && src[_i] == c) {
      _i++;
      return true;
    }
    return false;
  }

  double _expr() {
    var v = _term();
    while (true) {
      if (_eat('+')) {
        v += _term();
      } else if (_eat('-')) {
        v -= _term();
      } else {
        return v;
      }
    }
  }

  double _term() {
    var v = _power();
    while (true) {
      if (_eat('*')) {
        v *= _power();
      } else if (_eat('/')) {
        final d = _power();
        if (d == 0) throw const FormatException('Деление на ноль');
        v /= d;
      } else {
        return v;
      }
    }
  }

  double _power() {
    final b = _unary();
    if (_eat('^')) return math.pow(b, _power()).toDouble();
    return b;
  }

  double _unary() {
    if (_eat('-')) return -_unary();
    if (_eat('+')) return _unary();
    return _withUnit(_atom());
  }

  double _withUnit(double v) {
    _ws();
    final start = _i;
    final id = _ident();
    switch (id) {
      case 'mm':
      case 'мм':
        return v;
      case 'cm':
      case 'см':
        return v * 10;
      case 'm':
      case 'м':
        return v * 1000;
      case 'in':
        return v * 25.4;
      case 'deg':
      case '°':
        return v * math.pi / 180;
      case 'rad':
        return v;
      case null:
        if (_eat('°')) return v * math.pi / 180;
        return v;
      default:
        _i = start; // не единица — пусть разбирает вызывающий
        return v;
    }
  }

  String? _ident() {
    _ws();
    final s = _i;
    while (_i < src.length && RegExp(r'[A-Za-zА-Яа-я_0-9]').hasMatch(src[_i])) {
      if (_i == s && RegExp(r'[0-9]').hasMatch(src[_i])) break;
      _i++;
    }
    return _i > s ? src.substring(s, _i) : null;
  }

  double _atom() {
    _ws();
    if (_eat('(')) {
      final v = _expr();
      if (!_eat(')')) throw const FormatException('Не закрыта скобка');
      return v;
    }
    final m = (_fnDepth > 0 ? RegExp(r'[0-9]+(\.[0-9]+)?') : RegExp(r'[0-9]+([.,][0-9]+)?'))
        .matchAsPrefix(src, _i);
    if (m != null) {
      _i = m.end;
      return double.parse(m.group(0)!.replaceAll(',', '.'));
    }
    final id = _ident();
    if (id == null) {
      throw FormatException(_i < src.length ? 'Неожиданный символ «${src[_i]}»' : 'Выражение не закончено');
    }
    if (id == 'pi') return math.pi;
    const fns = {'sin', 'cos', 'tan', 'sqrt', 'abs', 'min', 'max', 'round', 'floor', 'ceil'};
    if (fns.contains(id)) {
      if (!_eat('(')) throw FormatException('После $id нужна скобка');
      _fnDepth++;
      final args = <double>[_expr()];
      while (_eat(',') || _eat(';')) {
        args.add(_expr());
      }
      _fnDepth--;
      if (!_eat(')')) throw const FormatException('Не закрыта скобка');
      double a(int i) => i < args.length ? args[i] : throw FormatException('$id: мало аргументов');
      return switch (id) {
        'sin' => math.sin(a(0)),
        'cos' => math.cos(a(0)),
        'tan' => math.tan(a(0)),
        'sqrt' => math.sqrt(a(0)),
        'abs' => a(0).abs(),
        'min' => args.reduce(math.min),
        'max' => args.reduce(math.max),
        'round' => a(0).roundToDouble(),
        'floor' => a(0).floorToDouble(),
        _ => a(0).ceilToDouble(),
      };
    }
    final v = lookup(id);
    if (v == null) throw FormatException('Неизвестное имя «$id»');
    return v;
  }
}
