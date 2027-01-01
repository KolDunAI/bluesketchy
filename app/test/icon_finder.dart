import 'package:bluesketch/widgets/bs_icons.dart';
import 'package:flutter_test/flutter_test.dart';

/// Виджет с этим значком.
Finder findBsIcon(BsIcon icon) =>
    find.byWidgetPredicate((w) => w is BsIconView && w.icon == icon);
