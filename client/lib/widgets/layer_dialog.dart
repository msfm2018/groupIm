import 'package:layerx/layerx.dart';
import 'package:material_ui/material_ui.dart';

/// Opens existing application dialog content through the LayerX modal stack.
Future<T?> showLayerDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  return LayerX.custom<T>(
    Builder(builder: builder),
    barrierDismissible: barrierDismissible,
  );
}

void dismissLayerDialog<T>(BuildContext context, [T? result]) {
  LayerX.dismiss<T>(context, result);
}
