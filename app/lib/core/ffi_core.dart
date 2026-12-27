/// Реализация [BlueSketchCore] поверх настоящего ядра (libbluesketch) через
/// dart:ffi. Сигнатуры повторяют core/include/bluesketch.h (API 0.2.0);
/// смысл и JSON-схемы — docs/ffi-api.md.
///
/// Привязки написаны вручную (lookupFunction), без ffigen: функций немного,
/// а так не нужен шаг генерации в сборке. При смене API сверять с заголовком.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../model/gpu_view.dart' show GpuView;
import 'core_api.dart';

// ---------------------------------------------------------------------------
// Структуры C
// ---------------------------------------------------------------------------

final class _BsValue extends Struct {
  @Double()
  external double value;
  @Int32()
  external int dim;
  @Int32()
  external int pad;
}

final class _BsSnap extends Struct {
  @Int32()
  external int kind;
  @Int32()
  external int pad;
  @Int64()
  external int target;
  @Double()
  external double x;
  @Double()
  external double y;
}

final class _BsSkEntity extends Struct {
  @Int64()
  external int id;
  @Int32()
  external int type;
  @Uint32()
  external int flags;
  @Array(3)
  external Array<Int64> pts;
  @Array(6)
  external Array<Double> g;
}

final class _BsSkConstraint extends Struct {
  @Int64()
  external int id;
  @Int32()
  external int type;
  @Uint32()
  external int flags;
  @Array(4)
  external Array<Int64> refs;
  @Int32()
  external int nrefs;
  @Int32()
  external int pad;
  @Double()
  external double value;
  @Double()
  external double labelX;
  @Double()
  external double labelY;
  @Int64()
  external int paramId;
}

final class _BsSkSnapshot extends Struct {
  @Uint64()
  external int revision;
  @Int32()
  external int solveStatus;
  @Int32()
  external int dof;
  @Int32()
  external int nEntities;
  @Int32()
  external int nConstraints;
  external Pointer<_BsSkEntity> entities;
  external Pointer<_BsSkConstraint> constraints;
  @Double()
  external double solveMs;
}

final class _BsBodyMesh extends Struct {
  @Int64()
  external int bodyId;
  @Uint32()
  external int flags;
  @Uint32()
  external int colorRgba;
  external Pointer<Float> positions;
  external Pointer<Float> normals;
  external Pointer<Uint32> indices;
  external Pointer<Int32> triFace;
  external Pointer<Float> edgePositions;
  external Pointer<Int32> segEdge;
  @Int32()
  external int nVertices;
  @Int32()
  external int nTriangles;
  @Int32()
  external int nFaces;
  @Int32()
  external int nEdgeSegments;
  @Int32()
  external int nEdges;
  @Int32()
  external int pad;
  @Array(6)
  external Array<Double> bbox;
}

final class _BsDatum extends Struct {
  @Int64()
  external int featureId;
  @Int32()
  external int type;
  @Uint32()
  external int flags;
  @Array(3)
  external Array<Double> origin;
  @Array(3)
  external Array<Double> dir1;
  @Array(3)
  external Array<Double> dir2;
  @Double()
  external double size;
}

final class _BsSketchWire extends Struct {
  @Int64()
  external int featureId;
  @Uint32()
  external int flags;
  @Int32()
  external int nSegments;
  external Pointer<Float> positions;
  external Pointer<Uint8> segKind;
}

final class _BsStlOptions extends Struct {
  @Int32()
  external int binary;
  @Int32()
  external int quality;
  @Double()
  external double linearDeflection;
  @Double()
  external double angularDeflection;
  @Int32()
  external int units;
  @Int32()
  external int perBodyFiles;
}

typedef _Doc = Pointer<Void>;
typedef _Sk = Pointer<Void>;
typedef _Scene = Pointer<Void>;
typedef _Str = Pointer<Utf8>;
typedef _OutStr = Pointer<Pointer<Utf8>>;
typedef _EventCbNative = Void Function(Pointer<Void>, Int32, Int64, Int64, Int64);

// ---------------------------------------------------------------------------
// Таблица функций
// ---------------------------------------------------------------------------

class _Bs {
  _Bs(DynamicLibrary l)
      : apiVersion = l.lookupFunction<Int32 Function(), int Function()>('bs_api_version'),
        init = l.lookupFunction<Int32 Function(_Str), int Function(_Str)>('bs_init'),
        shutdown = l.lookupFunction<Void Function(), void Function()>('bs_shutdown'),
        lastErrorJson = l.lookupFunction<_Str Function(), _Str Function()>('bs_last_error_json'),
        free = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('bs_free'),
        trimMemory = l.lookupFunction<Void Function(Int32), void Function(int)>('bs_trim_memory'),
        setLowMemory = l.lookupFunction<Void Function(Int32), void Function(int)>('bs_set_low_memory_mode'),
        has3d = l.lookupFunction<Int32 Function(), int Function()>('bs_has_3d'),
        setEventCallback = l.lookupFunction<
            Void Function(Pointer<NativeFunction<_EventCbNative>>, Pointer<Void>),
            void Function(Pointer<NativeFunction<_EventCbNative>>, Pointer<Void>)>('bs_set_event_callback'),
        docNew = l.lookupFunction<_Doc Function(_Str), _Doc Function(_Str)>('bs_doc_new'),
        docClose = l.lookupFunction<Void Function(_Doc), void Function(_Doc)>('bs_doc_close'),
        docId = l.lookupFunction<Int64 Function(_Doc), int Function(_Doc)>('bs_doc_id'),
        docRevision = l.lookupFunction<Uint64 Function(_Doc), int Function(_Doc)>('bs_doc_revision'),
        docOpen = l.lookupFunction<Int32 Function(_Str, Pointer<_Doc>, Pointer<Uint32>),
            int Function(_Str, Pointer<_Doc>, Pointer<Uint32>)>('bs_doc_open'),
        docOpenBuffer = l.lookupFunction<Int32 Function(Pointer<Uint8>, Size, Pointer<_Doc>, Pointer<Uint32>),
            int Function(Pointer<Uint8>, int, Pointer<_Doc>, Pointer<Uint32>)>('bs_doc_open_buffer'),
        docSave = l.lookupFunction<Int32 Function(_Doc, _Str), int Function(_Doc, _Str)>('bs_doc_save'),
        docSaveBuffer = l.lookupFunction<Int32 Function(_Doc, Pointer<Pointer<Uint8>>, Pointer<Size>),
            int Function(_Doc, Pointer<Pointer<Uint8>>, Pointer<Size>)>('bs_doc_save_buffer'),
        docSaveRecovery = l.lookupFunction<Int32 Function(_Doc, _Str), int Function(_Doc, _Str)>('bs_doc_save_recovery'),
        docIsDirty = l.lookupFunction<Int32 Function(_Doc), int Function(_Doc)>('bs_doc_is_dirty'),
        exportStl = l.lookupFunction<
            Int32 Function(_Doc, _Str, Pointer<Int64>, Int32, Pointer<_BsStlOptions>, Pointer<Int64>),
            int Function(_Doc, _Str, Pointer<Int64>, int, Pointer<_BsStlOptions>, Pointer<Int64>)>('bs_export_stl'),
        export3mf = l.lookupFunction<
            Int32 Function(_Doc, _Str, Pointer<Int64>, Int32, Pointer<_BsStlOptions>, Pointer<Int64>),
            int Function(_Doc, _Str, Pointer<Int64>, int, Pointer<_BsStlOptions>, Pointer<Int64>)>('bs_export_3mf'),
        docDistance = l.lookupFunction<Int32 Function(_Doc, _Str, _Str, Pointer<Double>),
            int Function(_Doc, _Str, _Str, Pointer<Double>)>('bs_doc_distance'),
        paintSetJson = l.lookupFunction<Int32 Function(_Doc, _Str), int Function(_Doc, _Str)>('bs_doc_paint_set_json'),
        paintJson = l.lookupFunction<Int32 Function(_Doc, _OutStr), int Function(_Doc, _OutStr)>('bs_doc_paint_json'),
        sceneBodyTriColors = l.lookupFunction<Pointer<Uint32> Function(_Scene, Int32),
            Pointer<Uint32> Function(_Scene, int)>('bs_scene_body_tri_colors'),
        jobCancel = l.lookupFunction<Int32 Function(Int64), int Function(int)>('bs_job_cancel'),
        docSetThumbnail = l.lookupFunction<Int32 Function(_Doc, Pointer<Uint8>, Size),
            int Function(_Doc, Pointer<Uint8>, int)>('bs_doc_set_thumbnail_png'),
        docSetEntry = l.lookupFunction<Int32 Function(_Doc, _Str, Pointer<Uint8>, Size),
            int Function(_Doc, _Str, Pointer<Uint8>, int)>('bs_doc_set_entry'),
        docGetEntry = l.lookupFunction<Int32 Function(_Doc, _Str, Pointer<Pointer<Uint8>>, Pointer<Size>),
            int Function(_Doc, _Str, Pointer<Pointer<Uint8>>, Pointer<Size>)>('bs_doc_get_entry'),
        docListEntries = l.lookupFunction<Int32 Function(_Doc, _Str, _OutStr), int Function(_Doc, _Str, _OutStr)>(
            'bs_doc_list_entries'),
        docInfoJson = l.lookupFunction<Int32 Function(_Doc, _OutStr), int Function(_Doc, _OutStr)>('bs_doc_info_json'),
        docSetInfoJson = l.lookupFunction<Int32 Function(_Doc, _Str), int Function(_Doc, _Str)>('bs_doc_set_info_json'),
        filePeekJson = l.lookupFunction<Int32 Function(_Str, _OutStr), int Function(_Str, _OutStr)>('bs_file_peek_json'),
        fileThumbnail = l.lookupFunction<Int32 Function(_Str, Pointer<Pointer<Uint8>>, Pointer<Size>),
            int Function(_Str, Pointer<Pointer<Uint8>>, Pointer<Size>)>('bs_file_thumbnail'),
        docUndo = l.lookupFunction<Int32 Function(_Doc), int Function(_Doc)>('bs_doc_undo'),
        docRedo = l.lookupFunction<Int32 Function(_Doc), int Function(_Doc)>('bs_doc_redo'),
        docUndoStateJson = l.lookupFunction<Int32 Function(_Doc, _OutStr), int Function(_Doc, _OutStr)>('bs_doc_undo_state_json'),
        docBeginGroup = l.lookupFunction<Int32 Function(_Doc, _Str), int Function(_Doc, _Str)>('bs_doc_begin_group'),
        docEndGroup = l.lookupFunction<Int32 Function(_Doc), int Function(_Doc)>('bs_doc_end_group'),
        timelineJson = l.lookupFunction<Int32 Function(_Doc, _OutStr), int Function(_Doc, _OutStr)>('bs_doc_timeline_json'),
        setRollback = l.lookupFunction<Int32 Function(_Doc, Int32), int Function(_Doc, int)>('bs_doc_set_rollback'),
        featureAdd = l.lookupFunction<Int32 Function(_Doc, _Str, _Str, Pointer<Int64>),
            int Function(_Doc, _Str, _Str, Pointer<Int64>)>('bs_feature_add'),
        featureUpdate = l.lookupFunction<Int32 Function(_Doc, Int64, _Str), int Function(_Doc, int, _Str)>('bs_feature_update'),
        featureGetJson = l.lookupFunction<Int32 Function(_Doc, Int64, _OutStr), int Function(_Doc, int, _OutStr)>('bs_feature_get_json'),
        featureDelete = l.lookupFunction<Int32 Function(_Doc, Int64), int Function(_Doc, int)>('bs_feature_delete'),
        featureReplaceRef = l.lookupFunction<Int32 Function(_Doc, Int64, _Str, _Str, Pointer<Int64>),
            int Function(_Doc, int, _Str, _Str, Pointer<Int64>)>('bs_feature_replace_ref'),
        featureRename = l.lookupFunction<Int32 Function(_Doc, Int64, _Str), int Function(_Doc, int, _Str)>('bs_feature_rename'),
        featureSuppress = l.lookupFunction<Int32 Function(_Doc, Int64, Int32), int Function(_Doc, int, int)>('bs_feature_suppress'),
        featureSetVisible =
            l.lookupFunction<Int32 Function(_Doc, Int64, Int32), int Function(_Doc, int, int)>('bs_feature_set_visible'),
        featureMove = l.lookupFunction<Int32 Function(_Doc, Int64, Int32), int Function(_Doc, int, int)>('bs_feature_move'),
        featureMoveRange = l.lookupFunction<Int32 Function(_Doc, Int64, Pointer<Int32>, Pointer<Int32>),
            int Function(_Doc, int, Pointer<Int32>, Pointer<Int32>)>('bs_feature_move_range'),
        preview = l.lookupFunction<Int32 Function(_Doc, _Str, _Str, Int64, Pointer<Int64>),
            int Function(_Doc, _Str, _Str, int, Pointer<Int64>)>('bs_preview'),
        previewClear = l.lookupFunction<Int32 Function(_Doc), int Function(_Doc)>('bs_preview_clear'),
        paramsJson = l.lookupFunction<Int32 Function(_Doc, _OutStr), int Function(_Doc, _OutStr)>('bs_params_json'),
        paramAdd = l.lookupFunction<Int32 Function(_Doc, _Str, _Str, _Str, Pointer<Int64>),
            int Function(_Doc, _Str, _Str, _Str, Pointer<Int64>)>('bs_param_add'),
        paramSetExpr = l.lookupFunction<Int32 Function(_Doc, Int64, _Str), int Function(_Doc, int, _Str)>('bs_param_set_expr'),
        paramRename = l.lookupFunction<Int32 Function(_Doc, Int64, _Str), int Function(_Doc, int, _Str)>('bs_param_rename'),
        paramDelete = l.lookupFunction<Int32 Function(_Doc, Int64, Int32), int Function(_Doc, int, int)>('bs_param_delete'),
        exprEval = l.lookupFunction<Int32 Function(_Doc, _Str, Int64, Int32, Pointer<_BsValue>),
            int Function(_Doc, _Str, int, int, Pointer<_BsValue>)>('bs_expr_eval'),
        formatValue = l.lookupFunction<Int32 Function(_Doc, Double, Int32, _OutStr),
            int Function(_Doc, double, int, _OutStr)>('bs_format_value'),
        sketchOpen = l.lookupFunction<Int32 Function(_Doc, Int64, Pointer<_Sk>),
            int Function(_Doc, int, Pointer<_Sk>)>('bs_sketch_open'),
        sketchClose = l.lookupFunction<Int32 Function(_Sk, Int32), int Function(_Sk, int)>('bs_sketch_close'),
        sketchPlane = l.lookupFunction<Int32 Function(_Sk, Pointer<Double>), int Function(_Sk, Pointer<Double>)>('bs_sketch_plane'),
        sketchUndo = l.lookupFunction<Int32 Function(_Sk), int Function(_Sk)>('bs_sketch_undo'),
        sketchRedo = l.lookupFunction<Int32 Function(_Sk), int Function(_Sk)>('bs_sketch_redo'),
        sketchUndoState = l.lookupFunction<Int32 Function(_Sk, Pointer<Int32>, Pointer<Int32>),
            int Function(_Sk, Pointer<Int32>, Pointer<Int32>)>('bs_sketch_undo_state'),
        skAddPoint = l.lookupFunction<Int32 Function(_Sk, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, Pointer<Int64>)>('bs_sk_add_point'),
        skAddLine = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, Pointer<Int64>)>('bs_sk_add_line'),
        skAddCircle = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, Pointer<Int64>)>('bs_sk_add_circle'),
        skAddArc = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, double, Pointer<Int64>)>('bs_sk_add_arc'),
        skAddArc3pt = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, double, double, Pointer<Int64>)>('bs_sk_add_arc_3pt'),
        skAddRect = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, Pointer<Int64>)>('bs_sk_add_rect'),
        skAddRectCenter = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, Pointer<Int64>)>('bs_sk_add_rect_center'),
        skAddRect3pt = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, double, double, Pointer<Int64>)>('bs_sk_add_rect_3pt'),
        skAddPolygon = l.lookupFunction<
            Int32 Function(_Sk, Double, Double, Double, Double, Int32, Int32, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, int, int, Pointer<Int64>)>('bs_sk_add_polygon'),
        skAddSlot = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, double, Pointer<Int64>)>('bs_sk_add_slot'),
        skAddEllipse = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, double, Pointer<Int64>)>('bs_sk_add_ellipse'),
        skAddEllipseArc = l.lookupFunction<
            Int32 Function(_Sk, Double, Double, Double, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, double, double, double, Pointer<Int64>)>('bs_sk_add_ellipse_arc'),
        skAddSpline = l.lookupFunction<Int32 Function(_Sk, Pointer<Double>, Int32, Int32, _OutStr),
            int Function(_Sk, Pointer<Double>, int, int, _OutStr)>('bs_sk_add_spline'),
        skAddConic = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Double, Double, Double, Double, _OutStr),
            int Function(_Sk, double, double, double, double, double, double, double, _OutStr)>('bs_sk_add_conic'),
        skAddBlend = l.lookupFunction<Int32 Function(_Sk, Int64, Double, Double, Int64, Double, Double, _OutStr),
            int Function(_Sk, int, double, double, int, double, double, _OutStr)>('bs_sk_add_blend'),
        skCurvesJson = l.lookupFunction<Int32 Function(_Sk, _OutStr), int Function(_Sk, _OutStr)>('bs_sk_curves_json'),
        skAddArcSlot = l.lookupFunction<
            Int32 Function(_Sk, Double, Double, Double, Double, Double, Double, Pointer<Int64>),
            int Function(_Sk, double, double, double, double, double, double, Pointer<Int64>)>('bs_sk_add_arc_slot'),
        skMirror = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32, Int64, _OutStr),
            int Function(_Sk, Pointer<Int64>, int, int, _OutStr)>('bs_sk_mirror'),
        skPatternCircular = l.lookupFunction<
            Int32 Function(_Sk, Pointer<Int64>, Int32, Double, Double, Int32, Double, _OutStr),
            int Function(_Sk, Pointer<Int64>, int, double, double, int, double, _OutStr)>('bs_sk_pattern_circular'),
        skPatternGrid = l.lookupFunction<
            Int32 Function(_Sk, Pointer<Int64>, Int32, Double, Double, Int32, Double, Double, Double, Int32, Double,
                _OutStr),
            int Function(_Sk, Pointer<Int64>, int, double, double, int, double, double, double, int, double,
                _OutStr)>('bs_sk_pattern_grid'),
        skPatternPath = l.lookupFunction<
            Int32 Function(_Sk, Pointer<Int64>, Int32, Pointer<Int64>, Int32, Int32, Double, Int32, _OutStr),
            int Function(_Sk, Pointer<Int64>, int, Pointer<Int64>, int, int, double, int, _OutStr)>('bs_sk_pattern_path'),
        skTrim = l.lookupFunction<Int32 Function(_Sk, Int64, Double, Double, _OutStr),
            int Function(_Sk, int, double, double, _OutStr)>('bs_sk_trim'),
        skExtend = l.lookupFunction<Int32 Function(_Sk, Int64, Double, Double, _OutStr),
            int Function(_Sk, int, double, double, _OutStr)>('bs_sk_extend'),
        skBreak = l.lookupFunction<Int32 Function(_Sk, Int64, Double, Double, _OutStr),
            int Function(_Sk, int, double, double, _OutStr)>('bs_sk_break'),
        skFilletCorner = l.lookupFunction<Int32 Function(_Sk, Int64, Int64, Double, _OutStr),
            int Function(_Sk, int, int, double, _OutStr)>('bs_sk_fillet_corner'),
        skChamferCorner = l.lookupFunction<Int32 Function(_Sk, Int64, Int64, Double, Double, _OutStr),
            int Function(_Sk, int, int, double, double, _OutStr)>('bs_sk_chamfer_corner'),
        skOffset = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32, Double, Double, Double, _OutStr),
            int Function(_Sk, Pointer<Int64>, int, double, double, double, _OutStr)>('bs_sk_offset'),
        skTransform = l.lookupFunction<
            Int32 Function(_Sk, Pointer<Int64>, Int32, Double, Double, Double, Double, Double, Double, Int32, _OutStr),
            int Function(_Sk, Pointer<Int64>, int, double, double, double, double, double, double, int, _OutStr)>('bs_sk_transform'),
        skPattern = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32, Int32, Pointer<Utf8>, _OutStr),
            int Function(_Sk, Pointer<Int64>, int, int, Pointer<Utf8>, _OutStr)>('bs_sk_pattern'),
        skPatternUpdate = l.lookupFunction<Int32 Function(_Sk, Int64, Pointer<Utf8>, _OutStr),
            int Function(_Sk, int, Pointer<Utf8>, _OutStr)>('bs_sk_pattern_update'),
        skPatternsJson = l.lookupFunction<Int32 Function(_Sk, _OutStr), int Function(_Sk, _OutStr)>('bs_sk_patterns_json'),
        skPatternUnlink = l.lookupFunction<Int32 Function(_Sk, Int64), int Function(_Sk, int)>('bs_sk_pattern_unlink'),
        skChain = l.lookupFunction<Int32 Function(_Sk, Int64, Pointer<Int64>, Int32, Pointer<Int32>),
            int Function(_Sk, int, Pointer<Int64>, int, Pointer<Int32>)>('bs_sk_chain'),
        skDelete = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32), int Function(_Sk, Pointer<Int64>, int)>('bs_sk_delete'),
        skProjectEdges = l.lookupFunction<Int32 Function(_Sk, _Str, _OutStr), int Function(_Sk, _Str, _OutStr)>(
            'bs_sk_project_edges'),
        skSetConstruction = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32, Int32),
            int Function(_Sk, Pointer<Int64>, int, int)>('bs_sk_set_construction'),
        skUnexternal = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32), int Function(_Sk, Pointer<Int64>, int)>(
            'bs_sk_unexternal'),
        skSetProjectionPassive = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32, Int32),
            int Function(_Sk, Pointer<Int64>, int, int)>('bs_sk_set_projection_passive'),
        skProjectionsJson =
            l.lookupFunction<Int32 Function(_Sk, _OutStr), int Function(_Sk, _OutStr)>('bs_sk_projections_json'),
        skReplaceRefs = l.lookupFunction<Int32 Function(_Sk, Int64, Int64, _OutStr), int Function(_Sk, int, int, _OutStr)>(
            'bs_sk_replace_refs'),
        skAddConstraint = l.lookupFunction<Int32 Function(_Sk, Int32, Pointer<Int64>, Int32, Pointer<Int64>),
            int Function(_Sk, int, Pointer<Int64>, int, Pointer<Int64>)>('bs_sk_add_constraint'),
        skAddDimension = l.lookupFunction<
            Int32 Function(_Sk, Int32, Pointer<Int64>, Int32, _Str, Int32, Double, Double, Pointer<Int64>),
            int Function(_Sk, int, Pointer<Int64>, int, _Str, int, double, double, Pointer<Int64>)>('bs_sk_add_dimension'),
        skSetDimensionExpr = l.lookupFunction<Int32 Function(_Sk, Int64, _Str), int Function(_Sk, int, _Str)>('bs_sk_set_dimension_expr'),
        skSetDimensionDriving = l.lookupFunction<Int32 Function(_Sk, Int64, Int32), int Function(_Sk, int, int)>('bs_sk_set_dimension_driving'),
        skSetDimensionLabel = l.lookupFunction<Int32 Function(_Sk, Int64, Double, Double),
            int Function(_Sk, int, double, double)>('bs_sk_set_dimension_label'),
        skDeleteConstraints = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32),
            int Function(_Sk, Pointer<Int64>, int)>('bs_sk_delete_constraints'),
        skApplicable = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32, Pointer<Int32>, Int32, Pointer<Int32>),
            int Function(_Sk, Pointer<Int64>, int, Pointer<Int32>, int, Pointer<Int32>)>('bs_sk_applicable_constraints'),
        skDragBegin = l.lookupFunction<Int32 Function(_Sk, Pointer<Int64>, Int32, Double, Double),
            int Function(_Sk, Pointer<Int64>, int, double, double)>('bs_sk_drag_begin'),
        skDragMove = l.lookupFunction<Int32 Function(_Sk, Double, Double), int Function(_Sk, double, double)>('bs_sk_drag_move'),
        skDragEnd = l.lookupFunction<Int32 Function(_Sk, Int32), int Function(_Sk, int)>('bs_sk_drag_end'),
        skSnap = l.lookupFunction<
            Int32 Function(_Sk, Double, Double, Double, Pointer<Double>, Pointer<Int64>, Int32, Pointer<_BsSnap>),
            int Function(_Sk, double, double, double, Pointer<Double>, Pointer<Int64>, int, Pointer<_BsSnap>)>('bs_sk_snap'),
        skApplySnap = l.lookupFunction<Int32 Function(_Sk, Int64, Pointer<_BsSnap>, Pointer<Int64>),
            int Function(_Sk, int, Pointer<_BsSnap>, Pointer<Int64>)>('bs_sk_apply_snap'),
        skPick = l.lookupFunction<Int32 Function(_Sk, Double, Double, Double, Int32, Pointer<Int64>, Int32, Pointer<Int32>),
            int Function(_Sk, double, double, double, int, Pointer<Int64>, int, Pointer<Int32>)>('bs_sk_pick'),
        skPickRect = l.lookupFunction<
            Int32 Function(_Sk, Double, Double, Double, Double, Int32, Pointer<Int64>, Int32, Pointer<Int32>),
            int Function(_Sk, double, double, double, double, int, Pointer<Int64>, int, Pointer<Int32>)>('bs_sk_pick_rect'),
        skSnapshotGet = l.lookupFunction<Pointer<_BsSkSnapshot> Function(_Sk), Pointer<_BsSkSnapshot> Function(_Sk)>('bs_sk_snapshot_get'),
        skDimensionsJson = l.lookupFunction<Int32 Function(_Sk, _OutStr), int Function(_Sk, _OutStr)>('bs_sk_dimensions_json'),
        skProfilesJson = l.lookupFunction<Int32 Function(_Sk, _OutStr), int Function(_Sk, _OutStr)>('bs_sk_profiles_json'),
        skProfileAt = l.lookupFunction<Int32 Function(_Sk, Double, Double, _OutStr),
            int Function(_Sk, double, double, _OutStr)>('bs_sk_profile_at'),
        docSketchSnapshot = l.lookupFunction<Int32 Function(_Doc, Int64, Pointer<Pointer<_BsSkSnapshot>>),
            int Function(_Doc, int, Pointer<Pointer<_BsSkSnapshot>>)>('bs_doc_sketch_snapshot'),
        skSnapshotFree = l.lookupFunction<Void Function(Pointer<_BsSkSnapshot>),
            void Function(Pointer<_BsSkSnapshot>)>('bs_sk_snapshot_free'),
        docSketchCurvesJson = l.lookupFunction<Int32 Function(_Doc, Int64, _OutStr),
            int Function(_Doc, int, _OutStr)>('bs_doc_sketch_curves_json'),
        docSketchRefsJson = l.lookupFunction<Int32 Function(_Doc, Int64, _OutStr),
            int Function(_Doc, int, _OutStr)>('bs_doc_sketch_refs_json'),
        docBodyVerticesJson = l.lookupFunction<Int32 Function(_Doc, Int64, _OutStr),
            int Function(_Doc, int, _OutStr)>('bs_doc_body_vertices_json'),
        docSketchDimensionsJson = l.lookupFunction<Int32 Function(_Doc, Int64, _OutStr),
            int Function(_Doc, int, _OutStr)>('bs_doc_sketch_dimensions_json'),
        docSketchPlane = l.lookupFunction<Int32 Function(_Doc, Int64, Pointer<Double>),
            int Function(_Doc, int, Pointer<Double>)>('bs_doc_sketch_plane'),
        docSketchProfilesJson = l.lookupFunction<Int32 Function(_Doc, Int64, _OutStr),
            int Function(_Doc, int, _OutStr)>('bs_doc_sketch_profiles_json'),
        sceneAcquire = l.lookupFunction<_Scene Function(_Doc), _Scene Function(_Doc)>('bs_scene_acquire'),
        sceneAcquireBefore =
            l.lookupFunction<_Scene Function(_Doc, Int64), _Scene Function(_Doc, int)>('bs_scene_acquire_before'),
        sceneRelease = l.lookupFunction<Void Function(_Scene), void Function(_Scene)>('bs_scene_release'),
        sceneVersion = l.lookupFunction<Uint64 Function(_Scene), int Function(_Scene)>('bs_scene_version'),
        sceneBodyCount = l.lookupFunction<Int32 Function(_Scene), int Function(_Scene)>('bs_scene_body_count'),
        sceneBody = l.lookupFunction<Int32 Function(_Scene, Int32, Pointer<_BsBodyMesh>),
            int Function(_Scene, int, Pointer<_BsBodyMesh>)>('bs_scene_body'),
        sceneBodyRef = l.lookupFunction<_Str Function(_Scene, Int32), _Str Function(_Scene, int)>('bs_scene_body_ref'),
        sceneFaceRef = l.lookupFunction<_Str Function(_Scene, Int32, Int32), _Str Function(_Scene, int, int)>('bs_scene_face_ref'),
        sceneEdgeRef = l.lookupFunction<_Str Function(_Scene, Int32, Int32), _Str Function(_Scene, int, int)>('bs_scene_edge_ref'),
        lightTracerNew = l.lookupFunction<Pointer<Void> Function(_Scene), Pointer<Void> Function(_Scene)>('bs_light_tracer_new'),
        lightTracerFree = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('bs_light_tracer_free'),
        lightTracerOptions = l.lookupFunction<Int32 Function(Pointer<Void>, _Str), int Function(Pointer<Void>, _Str)>(
            'bs_light_tracer_options'),
        lightTracerStart = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<_BsView>, Int32, Int32, Int32, Pointer<Uint8>,
                Pointer<NativeFunction<_LightDone>>, Pointer<Void>, Int64),
            int Function(Pointer<Void>, Pointer<_BsView>, int, int, int, Pointer<Uint8>,
                Pointer<NativeFunction<_LightDone>>, Pointer<Void>, int)>('bs_light_tracer_start'),
        sceneLightsJson = l.lookupFunction<Int32 Function(_Scene, _OutStr), int Function(_Scene, _OutStr)>('bs_scene_lights_json'),
        sceneFaceInfoJson = l.lookupFunction<Int32 Function(_Scene, Int32, Int32, _OutStr),
            int Function(_Scene, int, int, _OutStr)>('bs_scene_face_info_json'),
        sceneDatumCount = l.lookupFunction<Int32 Function(_Scene), int Function(_Scene)>('bs_scene_datum_count'),
        sceneDatum = l.lookupFunction<Int32 Function(_Scene, Int32, Pointer<_BsDatum>),
            int Function(_Scene, int, Pointer<_BsDatum>)>('bs_scene_datum'),
        sceneDatumRef = l.lookupFunction<_Str Function(_Scene, Int32), _Str Function(_Scene, int)>('bs_scene_datum_ref'),
        sceneSketchCount = l.lookupFunction<Int32 Function(_Scene), int Function(_Scene)>('bs_scene_sketch_count'),
        sceneSketch = l.lookupFunction<Int32 Function(_Scene, Int32, Pointer<_BsSketchWire>),
            int Function(_Scene, int, Pointer<_BsSketchWire>)>('bs_scene_sketch');

  final int Function() apiVersion;
  final int Function(_Str) init;
  final void Function() shutdown;
  final _Str Function() lastErrorJson;
  final void Function(Pointer<Void>) free;
  final void Function(int) trimMemory;
  final void Function(int) setLowMemory;
  final int Function() has3d;
  final void Function(Pointer<NativeFunction<_EventCbNative>>, Pointer<Void>) setEventCallback;
  final _Doc Function(_Str) docNew;
  final void Function(_Doc) docClose;
  final int Function(_Doc) docId;
  final int Function(_Doc) docRevision;
  final int Function(_Str, Pointer<_Doc>, Pointer<Uint32>) docOpen;
  final int Function(Pointer<Uint8>, int, Pointer<_Doc>, Pointer<Uint32>) docOpenBuffer;
  final int Function(_Doc, _Str) docSave;
  final int Function(_Doc, Pointer<Pointer<Uint8>>, Pointer<Size>) docSaveBuffer;
  final int Function(_Doc, _Str) docSaveRecovery;
  final int Function(_Doc) docIsDirty;
  final int Function(_Doc, Pointer<Uint8>, int) docSetThumbnail;
  final int Function(_Doc, _Str, Pointer<Int64>, int, Pointer<_BsStlOptions>, Pointer<Int64>) exportStl;
  final int Function(_Doc, _Str, Pointer<Int64>, int, Pointer<_BsStlOptions>, Pointer<Int64>) export3mf;
  final int Function(_Doc, _Str) paintSetJson;
  final int Function(_Doc, _Str, _Str, Pointer<Double>) docDistance;
  final int Function(_Doc, _OutStr) paintJson;
  final Pointer<Uint32> Function(_Scene, int) sceneBodyTriColors;
  final int Function(int) jobCancel;
  final int Function(_Doc, _Str, Pointer<Uint8>, int) docSetEntry;
  final int Function(_Doc, _Str, Pointer<Pointer<Uint8>>, Pointer<Size>) docGetEntry;
  final int Function(_Doc, _Str, _OutStr) docListEntries;
  final int Function(_Doc, _OutStr) docInfoJson;
  final int Function(_Doc, _Str) docSetInfoJson;
  final int Function(_Str, _OutStr) filePeekJson;
  final int Function(_Str, Pointer<Pointer<Uint8>>, Pointer<Size>) fileThumbnail;
  final int Function(_Doc) docUndo;
  final int Function(_Doc) docRedo;
  final int Function(_Doc, _OutStr) docUndoStateJson;
  final int Function(_Doc, _Str) docBeginGroup;
  final int Function(_Doc) docEndGroup;
  final int Function(_Doc, _OutStr) timelineJson;
  final int Function(_Doc, int) setRollback;
  final int Function(_Doc, _Str, _Str, Pointer<Int64>) featureAdd;
  final int Function(_Doc, int, _Str) featureUpdate;
  final int Function(_Doc, int, _OutStr) featureGetJson;
  final int Function(_Doc, int) featureDelete;
  final int Function(_Doc, int, _Str, _Str, Pointer<Int64>) featureReplaceRef;
  final int Function(_Doc, int, _Str) featureRename;
  final int Function(_Doc, int, int) featureSuppress;
  final int Function(_Doc, int, int) featureSetVisible;
  final int Function(_Doc, int, int) featureMove;
  final int Function(_Doc, int, Pointer<Int32>, Pointer<Int32>) featureMoveRange;
  final int Function(_Doc, _Str, _Str, int, Pointer<Int64>) preview;
  final int Function(_Doc) previewClear;
  final int Function(_Doc, _OutStr) paramsJson;
  final int Function(_Doc, _Str, _Str, _Str, Pointer<Int64>) paramAdd;
  final int Function(_Doc, int, _Str) paramSetExpr;
  final int Function(_Doc, int, _Str) paramRename;
  final int Function(_Doc, int, int) paramDelete;
  final int Function(_Doc, _Str, int, int, Pointer<_BsValue>) exprEval;
  final int Function(_Doc, double, int, _OutStr) formatValue;
  final int Function(_Doc, int, Pointer<_Sk>) sketchOpen;
  final int Function(_Sk, int) sketchClose;
  final int Function(_Sk, Pointer<Double>) sketchPlane;
  final int Function(_Sk) sketchUndo;
  final int Function(_Sk) sketchRedo;
  final int Function(_Sk, Pointer<Int32>, Pointer<Int32>) sketchUndoState;
  final int Function(_Sk, double, double, Pointer<Int64>) skAddPoint;
  final int Function(_Sk, double, double, double, double, Pointer<Int64>) skAddLine;
  final int Function(_Sk, double, double, double, Pointer<Int64>) skAddCircle;
  final int Function(_Sk, double, double, double, double, double, Pointer<Int64>) skAddArc;
  final int Function(_Sk, double, double, double, double, double, double, Pointer<Int64>) skAddArc3pt;
  final int Function(_Sk, double, double, double, double, Pointer<Int64>) skAddRect;
  final int Function(_Sk, double, double, double, double, Pointer<Int64>) skAddRectCenter;
  final int Function(_Sk, double, double, double, double, double, double, Pointer<Int64>) skAddRect3pt;
  final int Function(_Sk, double, double, double, double, int, int, Pointer<Int64>) skAddPolygon;
  final int Function(_Sk, double, double, double, double, double, Pointer<Int64>) skAddSlot;
  final int Function(_Sk, double, double, double, double, double, double, Pointer<Int64>) skAddArcSlot;
  final int Function(_Sk, Pointer<Int64>, int, int, _OutStr) skMirror;
  final int Function(_Sk, Pointer<Int64>, int, double, double, int, double, _OutStr) skPatternCircular;
  final int Function(_Sk, Pointer<Int64>, int, Pointer<Int64>, int, int, double, int, _OutStr) skPatternPath;
  final int Function(_Sk, int, double, double, _OutStr) skTrim, skExtend, skBreak;
  final int Function(_Sk, double, double, double, double, double, Pointer<Int64>) skAddEllipse;
  final int Function(_Sk, double, double, double, double, double, double, double, Pointer<Int64>) skAddEllipseArc;
  final int Function(_Sk, Pointer<Double>, int, int, _OutStr) skAddSpline;
  final int Function(_Sk, double, double, double, double, double, double, double, _OutStr) skAddConic;
  final int Function(_Sk, int, double, double, int, double, double, _OutStr) skAddBlend;
  final int Function(_Sk, _OutStr) skCurvesJson;
  final int Function(_Sk, int, int, double, _OutStr) skFilletCorner;
  final int Function(_Sk, int, int, double, double, _OutStr) skChamferCorner;
  final int Function(_Sk, Pointer<Int64>, int, double, double, double, _OutStr) skOffset;
  final int Function(_Sk, Pointer<Int64>, int, double, double, double, double, double, double, int, _OutStr) skTransform;
  final int Function(_Sk, Pointer<Int64>, int, int, Pointer<Utf8>, _OutStr) skPattern;
  final int Function(_Sk, int, Pointer<Utf8>, _OutStr) skPatternUpdate;
  final int Function(_Sk, _OutStr) skPatternsJson;
  final int Function(_Sk, int) skPatternUnlink;
  final int Function(_Sk, Pointer<Int64>, int, double, double, int, double, double, double, int, double, _OutStr)
      skPatternGrid;
  final int Function(_Sk, int, Pointer<Int64>, int, Pointer<Int32>) skChain;
  final int Function(_Sk, Pointer<Int64>, int) skDelete;
  final int Function(_Sk, Pointer<Int64>, int, int) skSetConstruction;
  final int Function(_Sk, Pointer<Int64>, int) skUnexternal;
  final int Function(_Sk, Pointer<Int64>, int, int) skSetProjectionPassive;
  final int Function(_Sk, _OutStr) skProjectionsJson;
  final int Function(_Sk, int, int, _OutStr) skReplaceRefs;
  final int Function(_Sk, _Str, _OutStr) skProjectEdges;
  final int Function(_Sk, int, Pointer<Int64>, int, Pointer<Int64>) skAddConstraint;
  final int Function(_Sk, int, Pointer<Int64>, int, _Str, int, double, double, Pointer<Int64>) skAddDimension;
  final int Function(_Sk, int, _Str) skSetDimensionExpr;
  final int Function(_Sk, int, int) skSetDimensionDriving;
  final int Function(_Sk, int, double, double) skSetDimensionLabel;
  final int Function(_Sk, Pointer<Int64>, int) skDeleteConstraints;
  final int Function(_Sk, Pointer<Int64>, int, Pointer<Int32>, int, Pointer<Int32>) skApplicable;
  final int Function(_Sk, Pointer<Int64>, int, double, double) skDragBegin;
  final int Function(_Sk, double, double) skDragMove;
  final int Function(_Sk, int) skDragEnd;
  final int Function(_Sk, double, double, double, Pointer<Double>, Pointer<Int64>, int, Pointer<_BsSnap>) skSnap;
  final int Function(_Sk, int, Pointer<_BsSnap>, Pointer<Int64>) skApplySnap;
  final int Function(_Sk, double, double, double, int, Pointer<Int64>, int, Pointer<Int32>) skPick;
  final int Function(_Sk, double, double, double, double, int, Pointer<Int64>, int, Pointer<Int32>) skPickRect;
  final Pointer<_BsSkSnapshot> Function(_Sk) skSnapshotGet;
  final int Function(_Sk, _OutStr) skDimensionsJson;
  final int Function(_Sk, _OutStr) skProfilesJson;
  final int Function(_Sk, double, double, _OutStr) skProfileAt;
  final int Function(_Doc, int, Pointer<Pointer<_BsSkSnapshot>>) docSketchSnapshot;
  final void Function(Pointer<_BsSkSnapshot>) skSnapshotFree;
  final int Function(_Doc, int, _OutStr) docSketchDimensionsJson;
  final int Function(_Doc, int, _OutStr) docSketchRefsJson;
  final int Function(_Doc, int, _OutStr) docSketchCurvesJson;
  final int Function(_Doc, int, _OutStr) docBodyVerticesJson;
  final int Function(_Doc, int, Pointer<Double>) docSketchPlane;
  final int Function(_Doc, int, _OutStr) docSketchProfilesJson;
  final _Scene Function(_Doc) sceneAcquire;
  final _Scene Function(_Doc, int) sceneAcquireBefore;
  final void Function(_Scene) sceneRelease;
  final int Function(_Scene) sceneVersion;
  final int Function(_Scene) sceneBodyCount;
  final int Function(_Scene, int, Pointer<_BsBodyMesh>) sceneBody;
  final _Str Function(_Scene, int) sceneBodyRef;
  final _Str Function(_Scene, int, int) sceneFaceRef;
  final _Str Function(_Scene, int, int) sceneEdgeRef;
  final Pointer<Void> Function(_Scene) lightTracerNew;
  final void Function(Pointer<Void>) lightTracerFree;
  final int Function(Pointer<Void>, _Str) lightTracerOptions;
  final int Function(Pointer<Void>, Pointer<_BsView>, int, int, int, Pointer<Uint8>,
      Pointer<NativeFunction<_LightDone>>, Pointer<Void>, int) lightTracerStart;
  final int Function(_Scene, _OutStr) sceneLightsJson;
  final int Function(_Scene, int, int, _OutStr) sceneFaceInfoJson;
  final int Function(_Scene) sceneDatumCount;
  final int Function(_Scene, int, Pointer<_BsDatum>) sceneDatum;
  final _Str Function(_Scene, int) sceneDatumRef;
  final int Function(_Scene) sceneSketchCount;
  final int Function(_Scene, int, Pointer<_BsSketchWire>) sceneSketch;
}

// ---------------------------------------------------------------------------
// Вспомогательное
// ---------------------------------------------------------------------------

/// Короткоживущие выделения на один вызов.
class _Scratch {
  final _ptrs = <Pointer>[];

  Pointer<T> alloc<T extends SizedNativeType>(int bytes) {
    final p = calloc<Uint8>(bytes).cast<T>();
    _ptrs.add(p);
    return p;
  }

  _Str str(String? s) {
    if (s == null) return nullptr;
    final p = s.toNativeUtf8(allocator: calloc);
    _ptrs.add(p);
    return p;
  }

  Pointer<Int64> ids(List<int> ids) {
    final p = alloc<Int64>(8 * (ids.isEmpty ? 1 : ids.length));
    for (var i = 0; i < ids.length; i++) {
      p[i] = ids[i];
    }
    return p;
  }

  Pointer<Int64> i64() => alloc<Int64>(8);
  Pointer<Int32> i32() => alloc<Int32>(4);
  _OutStr outStr() => alloc<Pointer<Utf8>>(sizeOf<Pointer>());

  void dispose() {
    for (final p in _ptrs) {
      calloc.free(p);
    }
    _ptrs.clear();
  }
}

T _with<T>(T Function(_Scratch s) f) {
  final s = _Scratch();
  try {
    return f(s);
  } finally {
    s.dispose();
  }
}


// ---------------------------------------------------------------------------
// Ядро
// ---------------------------------------------------------------------------

class FfiCore implements BlueSketchCore {
  FfiCore._(DynamicLibrary lib, this._libPath) : _b = _Bs(lib);

  /// Имя или путь библиотеки: фоновые изоляты открывают её заново.
  final String _libPath;

  /// Открывает библиотеку ядра. [path] — явный путь (тесты, отладка);
  /// иначе имя по платформе, библиотека лежит рядом с приложением.
  /// Бросает ArgumentError/UnsupportedError, если библиотека не найдена.
  factory FfiCore.open([String? path]) {
    final name = path ??
        (Platform.isWindows
            ? 'bluesketch.dll'
            : Platform.isMacOS || Platform.isIOS
                ? 'libbluesketch.dylib'
                : 'libbluesketch.so');
    final core = FfiCore._(DynamicLibrary.open(name), name);
    // 3D-вид на видеокарте берёт bs_gpu_* из той же библиотеки
    GpuView.libPath ??= name;
    final v = core.apiVersion;
    // ядро новее приложения — подходит (новые функции только добавляются);
    // старее — нет: в нём нет функций, которые зовёт приложение
    final major = v ~/ 10000, minor = (v ~/ 100) % 100;
    if (major != kApiMajorMinor ~/ 100 || minor < kApiMajorMinor % 100) {
      throw UnsupportedError(
          'ядро API $major.$minor.${v % 100}, приложению нужно ${kApiMajorMinor ~/ 100}.${kApiMajorMinor % 100} или новее');
    }
    return core;
  }

  /// major*100 + minor, с которыми собраны эти привязки.
  static const kApiMajorMinor = 33;

  final _Bs _b;
  final _events = StreamController<CoreEvent>.broadcast();
  NativeCallable<_EventCbNative>? _callback;

  void _check(int status) {
    if (status >= 0) return;
    throw _error(status);
  }

  CoreException _error(int status) {
    final raw = _b.lastErrorJson();
    return _errorFromJson(status, raw == nullptr ? '' : raw.toDartString());
  }

  /// Разбор bs_last_error_json (в том числе прочитанного в другом изоляте).
  CoreException _errorFromJson(int status, String text) {
    var message = 'Ошибка ядра ($status)';
    int? pos, len;
    var items = const <Map<String, Object?>>[];
    if (text.isNotEmpty) {
      try {
        final j = jsonDecode(text) as Map<String, Object?>;
        message = j['message'] as String? ?? message;
        pos = (j['pos'] as num?)?.toInt();
        len = (j['len'] as num?)?.toInt();
        items = [
          for (final i in (j['items'] as List? ?? const []))
            if (i is Map) i.cast<String, Object?>()
        ];
      } on FormatException {
        message = text;
      }
    }
    if (pos != null && pos < 0) pos = null;
    return CoreException(CoreStatus.of(status), message, pos: pos, len: len, items: items);
  }

  /// Вызов, возвращающий char** — строка ядра, освобождается bs_free.
  String _outString(int Function(_OutStr out) call) => _with((s) {
        final out = s.outStr();
        _check(call(out));
        final p = out.value;
        if (p == nullptr) return '';
        try {
          return p.toDartString();
        } finally {
          _b.free(p.cast());
        }
      });

  Object? _outJson(int Function(_OutStr out) call) {
    final t = _outString(call);
    return t.isEmpty ? null : jsonDecode(t);
  }

  Uint8List _outBytes(int Function(Pointer<Pointer<Uint8>>, Pointer<Size>) call) => _with((s) {
        final data = s.alloc<Pointer<Uint8>>(sizeOf<Pointer>());
        final len = s.alloc<Size>(sizeOf<Size>());
        _check(call(data, len));
        final p = data.value;
        if (p == nullptr) return Uint8List(0);
        try {
          return Uint8List.fromList(p.asTypedList(len.value));
        } finally {
          _b.free(p.cast());
        }
      });

  @override
  int get apiVersion => _b.apiVersion();

  /// bs_has_3d() при первом вызове грузит 3D-модуль (50–200 мс), поэтому
  /// спрашиваем один раз в [init], а не из кадров.
  bool? _has3d;

  @override
  bool get has3d => _has3d ??= _b.has3d() != 0;

  @override
  Stream<CoreEvent> get events => _events.stream;

  @override
  Future<void> init({String? cacheDir, bool lowMemory = false}) async {
    final cfg = jsonEncode({
      'cache_dir': ?cacheDir,
      'low_memory': lowMemory,
    });
    _with((s) => _check(_b.init(s.str(cfg))));
    _callback ??= NativeCallable<_EventCbNative>.listener(_onEvent);
    _b.setEventCallback(_callback!.nativeFunction, nullptr);
    _has3d = _b.has3d() != 0;
  }

  void _onEvent(Pointer<Void> user, int event, int docId, int a, int b) {
    final kind = CoreEventKind.of(event);
    if (kind == null || _events.isClosed) return;
    _events.add(CoreEvent(kind, docId, a, b));
  }

  @override
  void setLowMemoryMode(bool on) => _b.setLowMemory(on ? 1 : 0);

  @override
  void trimMemory(int level) => _b.trimMemory(level);

  late final _pic = _PicFns(DynamicLibrary.open(_libPath));

  @override
  CorePicture openSvg(Uint8List text) => _with((s) {
        final buf = s.alloc<Uint8>(text.length + 1);
        buf.asTypedList(text.length).setAll(0, text);
        return _FfiPicture(this, _pic.openSvg(buf.cast(), text.length));
      });

  @override
  CorePicture openPixels(Uint8List rgba, int width, int height) => _with((s) {
        if (rgba.length < width * height * 4) throw ArgumentError('rgba');
        final buf = s.alloc<Uint8>(rgba.length + 1);
        buf.asTypedList(rgba.length).setAll(0, rgba);
        return _FfiPicture(this, _pic.openRgba(buf, width, height));
      });

  @override
  CoreDocument newDocument({String? name, String units = 'mm'}) {
    final opts = jsonEncode({'name': ?name, 'units': units});
    final d = _with((s) => _b.docNew(s.str(opts)));
    if (d == nullptr) throw _error(CoreStatus.internal.code);
    return FfiDocument._(this, d);
  }

  /// Открытие — в фоновом изоляте: разбор большого проекта (кэш геометрии,
  /// решение чертежей) не останавливает интерфейс.
  @override
  Future<(CoreDocument, OpenFlags)> open(String path) async {
    final lib = _libPath;
    final (status, addr, flags, err) = await Isolate.run(() => _openInIsolate(lib, path));
    if (status < 0) throw _errorFromJson(status, err);
    return (FfiDocument._(this, Pointer<Void>.fromAddress(addr)) as CoreDocument, OpenFlags(flags));
  }

  @override
  Future<(CoreDocument, OpenFlags)> openBuffer(Uint8List bytes) async => _with((s) {
        final buf = s.alloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
        buf.asTypedList(bytes.length).setAll(0, bytes);
        final out = s.alloc<_Doc>(sizeOf<Pointer>());
        final flags = s.alloc<Uint32>(4);
        _check(_b.docOpenBuffer(buf, bytes.length, out, flags));
        return (FfiDocument._(this, out.value) as CoreDocument, OpenFlags(flags.value));
      });

  @override
  Future<FileInfo> peek(String path) async {
    final j = _with((s) {
      final p = s.str(path);
      return _outJson((o) => _b.filePeekJson(p, o));
    });
    return FileInfo.fromJson((j as Map).cast());
  }

  @override
  Future<Uint8List?> thumbnail(String path) async {
    try {
      final Uint8List png = _with((s) {
        final p = s.str(path);
        return _outBytes((d, l) => _b.fileThumbnail(p, d, l));
      });
      return png;
    } on CoreException catch (e) {
      if (e.status == CoreStatus.notFound) return null;
      rethrow;
    }
  }

  @override
  void shutdown() {
    _b.setEventCallback(nullptr, nullptr);
    _callback?.close();
    _callback = null;
    _b.shutdown();
    _events.close();
  }
}

// ---------------------------------------------------------------------------
// Документ
// ---------------------------------------------------------------------------

class FfiDocument implements CoreDocument {
  @override
  bool get supportsVisibility => true;

  @override
  void setFeatureVisible(int featureId, bool visible) =>
      _core._check(_b.featureSetVisible(_h, featureId, visible ? 1 : 0));

  FfiDocument._(this._core, this._d) : id = _core._b.docId(_d);

  final FfiCore _core;
  _Doc _d;
  _Bs get _b => _core._b;

  @override
  final int id;

  _Doc get _h {
    if (_d == nullptr) throw const CoreException(CoreStatus.invalidArg, 'Документ закрыт');
    return _d;
  }

  Map<String, Object?> _info() =>
      ((_core._outJson((o) => _b.docInfoJson(_h, o)) as Map?) ?? const {}).cast();

  @override
  int get revision => _b.docRevision(_h);

  @override
  bool get isDirty => _b.docIsDirty(_h) != 0;

  @override
  String get name => _info()['name'] as String? ?? '';

  @override
  String get units => _info()['units'] as String? ?? 'mm';

  @override
  void rename(String name) =>
      _with((s) => _core._check(_b.docSetInfoJson(_h, s.str(jsonEncode({'name': name})))));

  @override
  Timeline timeline() =>
      Timeline.fromJson((_core._outJson((o) => _b.timelineJson(_h, o)) as Map).cast());

  @override
  List<Parameter> params() => [
        for (final p in (_core._outJson((o) => _b.paramsJson(_h, o)) as List? ?? const []))
          Parameter.fromJson((p as Map).cast())
      ];

  @override
  UndoState undoState() {
    final j = (_core._outJson((o) => _b.docUndoStateJson(_h, o)) as Map).cast<String, Object?>();
    return UndoState(
      canUndo: j['can_undo'] as bool? ?? false,
      canRedo: j['can_redo'] as bool? ?? false,
      undoLabel: j['undo_label'] as String?,
      redoLabel: j['redo_label'] as String?,
    );
  }

  @override
  void undo() => _core._check(_b.docUndo(_h));

  @override
  void redo() => _core._check(_b.docRedo(_h));

  @override
  void beginGroup(String label) => _with((s) => _core._check(_b.docBeginGroup(_h, s.str(label))));

  @override
  void endGroup() => _core._check(_b.docEndGroup(_h));

  @override
  void setRollback(int index) => _core._check(_b.setRollback(_h, index));

  @override
  int addFeature(FeatureType type, Map<String, Object?> params) => _with((s) {
        final out = s.i64();
        _core._check(_b.featureAdd(_h, s.str(type.wire), s.str(jsonEncode(params)), out));
        return out.value;
      });

  @override
  void updateFeature(int featureId, Map<String, Object?> params) =>
      _with((s) => _core._check(_b.featureUpdate(_h, featureId, s.str(jsonEncode(params)))));

  @override
  Map<String, Object?> getFeature(int featureId) =>
      ((_core._outJson((o) => _b.featureGetJson(_h, featureId, o)) as Map?) ?? const {}).cast();

  @override
  void deleteFeature(int featureId) => _core._check(_b.featureDelete(_h, featureId));

  @override
  int replaceRef(int featureId, String oldRef, String newRef) => _with((s) {
        final n = calloc<Int64>();
        try {
          _core._check(_b.featureReplaceRef(_h, featureId, s.str(oldRef), s.str(newRef), n));
          return n.value;
        } finally {
          calloc.free(n);
        }
      });

  @override
  void renameFeature(int featureId, String name) =>
      _with((s) => _core._check(_b.featureRename(_h, featureId, s.str(name))));

  @override
  void suppressFeature(int featureId, bool suppressed) =>
      _core._check(_b.featureSuppress(_h, featureId, suppressed ? 1 : 0));

  @override
  void moveFeature(int featureId, int newIndex) => _core._check(_b.featureMove(_h, featureId, newIndex));

  @override
  (int, int) moveRange(int featureId) => _with((s) {
        final lo = s.i32(), hi = s.i32();
        _core._check(_b.featureMoveRange(_h, featureId, lo, hi));
        return (lo.value, hi.value);
      });

  @override
  int preview(FeatureType type, Map<String, Object?> params, {int replaceFeatureId = 0}) => _with((s) {
        final out = s.i64();
        _core._check(_b.preview(_h, s.str(type.wire), s.str(jsonEncode(params)), replaceFeatureId, out));
        return out.value;
      });

  @override
  void clearPreview() {
    final st = _b.previewClear(_h);
    // Без 3D-модуля предпросмотра нет и убирать нечего.
    if (st != CoreStatus.no3d.code) _core._check(st);
  }

  @override
  int addParam(String name, String expr, {String comment = ''}) => _with((s) {
        final out = s.i64();
        _core._check(_b.paramAdd(_h, s.str(name), s.str(expr), s.str(comment), out));
        return out.value;
      });

  @override
  void setParamExpr(int paramId, String expr) =>
      _with((s) => _core._check(_b.paramSetExpr(_h, paramId, s.str(expr))));

  @override
  void renameParam(int paramId, String name) =>
      _with((s) => _core._check(_b.paramRename(_h, paramId, s.str(name))));

  @override
  void deleteParam(int paramId, {bool force = false}) => _core._check(_b.paramDelete(_h, paramId, force ? 1 : 0));

  @override
  CoreValue evalExpr(String expr, {int contextFeatureId = 0, ValueDim expected = ValueDim.any}) => _with((s) {
        final out = s.alloc<_BsValue>(sizeOf<_BsValue>());
        _core._check(_b.exprEval(_h, s.str(expr), contextFeatureId, expected.code, out));
        return CoreValue(out.ref.value, ValueDim.of(out.ref.dim));
      });

  @override
  String formatValue(double value, ValueDim dim) => _core._outString((o) => _b.formatValue(_h, value, dim.code, o));

  FfiSketchSession? _session;

  @override
  SketchSession openSketch(int sketchFeatureId) => _with((s) {
        final out = s.alloc<_Sk>(sizeOf<Pointer>());
        _core._check(_b.sketchOpen(_h, sketchFeatureId, out));
        // Открыт успешно: при любой следующей ошибке — bs_sketch_close(sk, 0),
        // иначе документ останется с «открытым» скетчем.
        try {
          return _session = FfiSketchSession._(this, sketchFeatureId, out.value);
        } catch (_) {
          _b.sketchClose(out.value, 0);
          rethrow;
        }
      });

  @override
  List<SkProfile> sketchProfiles(int sketchFeatureId) =>
      _profiles(_core._outJson((o) => _b.docSketchProfilesJson(_h, sketchFeatureId, o)));

  @override
  SkSnapshot sketchSnapshot(int sketchFeatureId) => _with((s) {
        final out = s.alloc<Pointer<_BsSkSnapshot>>(sizeOf<Pointer>());
        _core._check(_b.docSketchSnapshot(_h, sketchFeatureId, out));
        SkSnapshot snap;
        try {
          snap = _snapshot(out.value);
        } finally {
          _b.skSnapshotFree(out.value);
        }
        // эллипсы и сплайны без сессии (0.18)
        return _attachCurves(snap, () => _core._outJson((o) => _b.docSketchCurvesJson(_h, sketchFeatureId, o)));
      });

  @override
  List<SkDimensionText> sketchDimensions(int sketchFeatureId) =>
      _dims(_core._outJson((o) => _b.docSketchDimensionsJson(_h, sketchFeatureId, o)));

  @override
  SketchRefs sketchRefs(int sketchFeatureId) {
    final j = _core._outJson((o) => _b.docSketchRefsJson(_h, sketchFeatureId, o));
    return j is Map ? SketchRefs.fromJson(j.cast()) : SketchRefs.empty;
  }

  @override
  List<BodyVertex> bodyVertices([int bodyId = 0]) {
    final j = _core._outJson((o) => _b.docBodyVerticesJson(_h, bodyId, o));
    return [for (final v in (j as List? ?? const [])) BodyVertex.fromJson((v as Map).cast())];
  }

  @override
  SketchPlane sketchPlane(int sketchFeatureId) => _with((s) {
        final m = s.alloc<Double>(8 * 12);
        _core._check(_b.docSketchPlane(_h, sketchFeatureId, m));
        return SketchPlane(List<double>.generate(12, (i) => m[i]));
      });

  @override
  Scene acquireScene() => FfiScene._(_core, _b.sceneAcquire(_h));

  @override
  Scene acquireSceneBefore(int featureId) {
    final h = _b.sceneAcquireBefore(_h, featureId);
    if (h == nullptr) {
      final raw = _b.lastErrorJson();
      final text = raw == nullptr ? '' : raw.toDartString();
      var code = CoreStatus.internal.code;
      try {
        code = ((jsonDecode(text) as Map)['code'] as num).toInt();
      } catch (_) {}
      throw _core._errorFromJson(code, text);
    }
    return FfiScene._(_core, h);
  }

  /// Сохранение — в фоновом изоляте (ядро держит документ только пока
  /// копирует его; кэш геометрии, сжатие и запись идут без блокировки).
  @override
  Future<void> save(String path) => _saveIn('bs_doc_save', path);

  Future<void> _saveIn(String fn, String path) async {
    final addr = _h.address;
    final lib = _core._libPath;
    _inflight++;
    try {
      final (status, text) = await Isolate.run(() => _saveInIsolate(lib, fn, addr, path));
      if (status < 0) throw _core._errorFromJson(status, text);
    } finally {
      _inflight--;
      if (_closeRequested && _inflight == 0) _reallyClose();
    }
  }

  @override
  int exportStl(String path, StlOptions opts, {List<int> bodyIds = const []}) => _with((s) {
        final o = s.alloc<_BsStlOptions>(sizeOf<_BsStlOptions>());
        o.ref
          ..binary = opts.binary ? 1 : 0
          ..quality = opts.quality.index
          ..linearDeflection = 0
          ..angularDeflection = 0
          ..units = opts.inches ? 1 : 0
          ..perBodyFiles = opts.perBodyFiles ? 1 : 0;
        final job = s.alloc<Int64>(8);
        _core._check(_b.exportStl(
            _h, s.str(path), bodyIds.isEmpty ? nullptr : s.ids(bodyIds), bodyIds.length, o, job));
        return job.value;
      });

  @override
  int export3mf(String path, {StlQuality quality = StlQuality.normal, List<int> bodyIds = const []}) => _with((s) {
        final o = s.alloc<_BsStlOptions>(sizeOf<_BsStlOptions>());
        o.ref
          ..binary = 1
          ..quality = quality.index
          ..linearDeflection = 0
          ..angularDeflection = 0
          ..units = 0
          ..perBodyFiles = 0;
        final job = s.alloc<Int64>(8);
        _core._check(_b.export3mf(
            _h, s.str(path), bodyIds.isEmpty ? nullptr : s.ids(bodyIds), bodyIds.length, o, job));
        return job.value;
      });

  @override
  List<PaintRule> paint() => [
        for (final r in (_core._outJson((o) => _b.paintJson(_h, o)) as List?) ?? const [])
          PaintRule.fromJson((r as Map).cast()),
      ];

  @override
  double distance(String refA, String refB) => _with((s) {
        final out = s.alloc<Double>(8);
        _core._check(_b.docDistance(_h, s.str(refA), s.str(refB), out));
        return out.value;
      });

  @override
  void setPaint(List<PaintRule> rules) =>
      _with((s) => _core._check(_b.paintSetJson(_h, s.str(jsonEncode([for (final r in rules) r.toJson()])))));

  @override
  void cancelJob(int jobId) => _b.jobCancel(jobId);

  @override
  Future<Uint8List> saveBuffer() async => _core._outBytes((d, l) => _b.docSaveBuffer(_h, d, l));

  @override
  Future<void> saveRecovery(String path) => _saveIn('bs_doc_save_recovery', path);

  @override
  void setThumbnailPng(Uint8List png) => _with((s) {
        final buf = s.alloc<Uint8>(png.isEmpty ? 1 : png.length);
        buf.asTypedList(png.length).setAll(0, png);
        _core._check(_b.docSetThumbnail(_h, buf, png.length));
      });

  @override
  List<PlacedImage> images({Map<String, Object?>? params, int feature = 0}) => _with((s) {
        final p = s.str(params == null ? null : jsonEncode(params));
        return [
          for (final j in (_core._outJson((o) => _core._pic.images(_h, p, feature, o)) as List? ?? const []))
            PlacedImage.fromJson((j as Map).cast())
        ];
      });

  @override
  void setEntry(String name, Uint8List? data) => _with((s) {
        if (data == null) {
          _core._check(_b.docSetEntry(_h, s.str(name), nullptr, 0));
          return;
        }
        final buf = s.alloc<Uint8>(data.isEmpty ? 1 : data.length);
        buf.asTypedList(data.length).setAll(0, data);
        _core._check(_b.docSetEntry(_h, s.str(name), buf, data.length));
      });

  @override
  Uint8List? getEntry(String name) {
    try {
      final Uint8List data = _with((s) {
        final n = s.str(name);
        return _core._outBytes((d, l) => _b.docGetEntry(_h, n, d, l));
      });
      return data;
    } on CoreException catch (e) {
      if (e.status == CoreStatus.notFound) return null;
      rethrow;
    }
  }

  @override
  List<({String name, int size})> listEntries(String prefix) {
    final j = _with((s) {
      final p = s.str(prefix);
      return _core._outJson((o) => _b.docListEntries(_h, p, o));
    });
    return [
      for (final e in (j as List? ?? const []))
        (name: (e as Map)['name'] as String, size: (e['size'] as num?)?.toInt() ?? 0)
    ];
  }

  /// Фоновые расчёты (bs_view_project) держат указатель документа:
  /// закрываем только когда они закончатся.
  int _inflight = 0;
  bool _closeRequested = false;

  @override
  Future<ShadowMap> computeShadow(Map<String, Object?> request) async {
    // сцена неизменяема: расчёту не мешают ни правки, ни закрытие документа
    final scene = _b.sceneAcquire(_h);
    if (scene == nullptr) throw const CoreException(CoreStatus.notFound, 'Сцена ещё не рассчитана');
    final addr = scene.address, path = _core._libPath, json = jsonEncode(request);
    try {
      final (status, error, map) = await Isolate.run(() => _shadowInIsolate(path, addr, json));
      if (map == null) throw _core._errorFromJson(status, error);
      return map;
    } finally {
      _b.sceneRelease(scene);
    }
  }

  @override
  Future<ViewProjection> projectView(ViewRequest request) async {
    final addr = _h.address;
    final path = _core._libPath;
    final json = jsonEncode(request.toJson());
    _inflight++;
    try {
      final (status, text) = await Isolate.run(() => _viewProjectInIsolate(path, addr, json));
      if (status < 0) throw _core._errorFromJson(status, text);
      return ViewProjection.fromJson((jsonDecode(text) as Map).cast());
    } finally {
      _inflight--;
      if (_closeRequested && _inflight == 0) _reallyClose();
    }
  }

  @override
  void close() {
    if (_d == nullptr || _closeRequested) return;
    _session?._abandon();
    _closeRequested = true;
    if (_inflight == 0) _reallyClose();
  }

  void _reallyClose() {
    if (_d == nullptr) return;
    // bs_doc_close ждёт поток пересчёта, а одна тяжёлая операция может
    // считаться долго: закрываем в фоне, интерфейс не ждёт.
    final addr = _d.address;
    final lib = _core._libPath;
    _d = nullptr;
    unawaited(Isolate.run(() => _closeInIsolate(lib, addr)));
  }
}

List<SkProfile> _profiles(Object? j) => [
      for (final p in (j as List? ?? const [])) SkProfile.fromJson((p as Map).cast())
    ];

List<SkDimensionText> _dims(Object? j) => [
      for (final d in (j as List? ?? const [])) SkDimensionText.fromJson((d as Map).cast())
    ];

/// Эллипсы и сплайны: полилинии и полюса (полюса — id точек чертежа).
SkSnapshot _attachCurves(SkSnapshot snap, Object? Function() curvesJson) {
  if (!snap.entities.any((e) =>
      e.type == SkEntityType.ellipse || e.type == SkEntityType.ellipseArc || e.type == SkEntityType.spline)) {
    return snap;
  }
  Object? j;
  try {
    j = curvesJson();
  } on CoreException {
    return snap;
  }
  List<Vec2>? pts(Object? l) => l is! List
      ? null
      : [for (var i = 0; i + 1 < l.length; i += 2) Vec2((l[i] as num).toDouble(), (l[i + 1] as num).toDouble())];
  final byId = {for (final e in snap.entities) e.id: e};
  List<Vec2>? poles(Object? l) => l is! List
      ? null
      : [
          for (final id in l)
            if (byId[(id as num).toInt()] case final p?) Vec2(p.g[0], p.g[1]),
        ];
  final m = {
    for (final c in (j as List? ?? const []))
      ((c as Map)['id'] as num).toInt(): (pts(c['poly']), poles(c['poles']))
  };
  return SkSnapshot(
    revision: snap.revision,
    solveStatus: snap.solveStatus,
    dof: snap.dof,
    entities: [
      for (final e in snap.entities)
        if (m[e.id] case final c?) e.withCurve(c.$1, c.$2) else e,
    ],
    constraints: snap.constraints,
    solveMs: snap.solveMs,
  );
}

/// Копирует снимок ядра в Dart-объекты (UI держит его между кадрами,
/// а указатель ядра живёт только до следующей правки).
SkSnapshot _snapshot(Pointer<_BsSkSnapshot> p) {
  if (p == nullptr) return SkSnapshot.empty;
  final s = p.ref;
  final ents = <SkEntity>[];
  for (var i = 0; i < s.nEntities; i++) {
    final e = (s.entities + i).ref;
    final type = SkEntityType.values.where((t) => t.code == e.type).firstOrNull;
    if (type == null) continue;
    ents.add(SkEntity(
      id: e.id,
      type: type,
      flags: e.flags,
      pts: [for (var k = 0; k < 3; k++) if (e.pts[k] != 0) e.pts[k]],
      g: List<double>.generate(6, (k) => e.g[k]),
    ));
  }
  final cons = <SkConstraint>[];
  for (var i = 0; i < s.nConstraints; i++) {
    final c = (s.constraints + i).ref;
    final type = SkConstraintType.values.where((t) => t.code == c.type).firstOrNull;
    if (type == null) continue;
    cons.add(SkConstraint(
      id: c.id,
      type: type,
      flags: c.flags,
      refs: [for (var k = 0; k < c.nrefs.clamp(0, 4); k++) c.refs[k]],
      value: c.value,
      label: Vec2(c.labelX, c.labelY),
      paramId: c.paramId,
    ));
  }
  return SkSnapshot(
    revision: s.revision,
    solveStatus: SolveStatus.values[s.solveStatus.clamp(0, SolveStatus.values.length - 1)],
    dof: s.dof,
    entities: ents,
    constraints: cons,
    solveMs: s.solveMs,
  );
}

// ---------------------------------------------------------------------------
// Сессия скетча
// ---------------------------------------------------------------------------

class FfiSketchSession implements SketchSession {
  FfiSketchSession._(this._doc, this.featureId, this._s) {
    plane = _with((s) {
      final m = s.alloc<Double>(8 * 12);
      _core._check(_b.sketchPlane(_s, m));
      return SketchPlane(List<double>.generate(12, (i) => m[i]));
    });
  }

  final FfiDocument _doc;
  FfiCore get _core => _doc._core;
  _Bs get _b => _doc._b;
  _Sk _s;

  @override
  final int featureId;

  @override
  late final SketchPlane plane;

  SkSnapshot? _cache;
  int _cacheRev = -1;

  _Sk get _h {
    if (_s == nullptr) throw const CoreException(CoreStatus.state, 'Скетч закрыт');
    return _s;
  }

  void _abandon() => _s = nullptr;

  void _check(int st) => _core._check(st);

  @override
  SkSnapshot get snapshot {
    // После закрытия — последний снимок: UI может дорисовать кадр.
    if (_s == nullptr) return _cache ?? SkSnapshot.empty;
    final p = _b.skSnapshotGet(_s);
    if (p == nullptr) return SkSnapshot.empty;
    final rev = p.ref.revision;
    if (_cache == null || rev != _cacheRev) {
      _cache = _withCurves(_snapshot(p));
      _cacheRev = rev;
    }
    return _cache!;
  }

  /// Эллипсы и сплайны: полилинии и полюса из bs_sk_curves_json.
  SkSnapshot _withCurves(SkSnapshot snap) => _attachCurves(snap, () => _core._outJson((o) => _b.skCurvesJson(_h, o)));

  @override
  List<int> addEllipse(Vec2 center, Vec2 majorEnd, double minor) =>
      _ids(3, (o) => _b.skAddEllipse(_h, center.x, center.y, majorEnd.x, majorEnd.y, minor, o));

  @override
  List<int> addEllipseArc(Vec2 center, Vec2 majorEnd, double minor, double t0, double t1) =>
      _ids(3, (o) => _b.skAddEllipseArc(_h, center.x, center.y, majorEnd.x, majorEnd.y, minor, t0, t1, o));

  int _curveId(Object? j, String key) => ((j as Map?)?[key] as num?)?.toInt() ?? 0;

  @override
  int addSpline(List<Vec2> pts, {bool fit = true}) => _with((s) {
        final xy = s.alloc<Double>(8 * 2 * pts.length);
        for (var i = 0; i < pts.length; i++) {
          xy[2 * i] = pts[i].x;
          xy[2 * i + 1] = pts[i].y;
        }
        return _curveId(_core._outJson((o) => _b.skAddSpline(_h, xy, pts.length, fit ? 1 : 0, o)), 'spline');
      });

  @override
  int addConic(Vec2 p0, Vec2 p1, Vec2 apex, double rho) =>
      _curveId(_core._outJson((o) => _b.skAddConic(_h, p0.x, p0.y, p1.x, p1.y, apex.x, apex.y, rho, o)), 'spline');

  @override
  int addBlend(int c1, Vec2 near1, int c2, Vec2 near2) {
    final j = _core._outJson((o) => _b.skAddBlend(_h, c1, near1.x, near1.y, c2, near2.x, near2.y, o));
    return _curveId(j, 'spline') != 0 ? _curveId(j, 'spline') : _curveId(j, 'id');
  }

  @override
  void undo() => _check(_b.sketchUndo(_h));

  @override
  void redo() => _check(_b.sketchRedo(_h));

  @override
  ({bool canUndo, bool canRedo}) get undoState => _with((s) {
        final u = s.i32(), r = s.i32();
        _check(_b.sketchUndoState(_h, u, r));
        return (canUndo: u.value != 0, canRedo: r.value != 0);
      });

  int _id(int Function(Pointer<Int64>) f) => _with((s) {
        final out = s.i64();
        _check(f(out));
        return out.value;
      });

  List<int> _ids(int n, int Function(Pointer<Int64>) f) => _with((s) {
        final out = s.alloc<Int64>(8 * n);
        _check(f(out));
        return List<int>.generate(n, (i) => out[i]);
      });

  @override
  List<SketchPicture> pictures() => [
        for (final j in (_core._outJson((o) => _core._pic.list(_h, o)) as List? ?? const []))
          SketchPicture.fromJson((j as Map).cast())
      ];

  @override
  int setPicture(CorePicture picture, Map<String, Object?> options, {int replace = 0}) => _with((s) {
        final j = _map(_core._outJson(
            (o) => _core._pic.set(_h, (picture as _FfiPicture)._h, s.str(jsonEncode(options)), replace, o)));
        return (j['picture'] as num).toInt();
      });

  @override
  void unlinkPicture(int id) => _check(_core._pic.unlink(_h, id));

  @override
  int addPoint(Vec2 p) => _id((o) => _b.skAddPoint(_h, p.x, p.y, o));

  @override
  int addLine(Vec2 a, Vec2 b) => _id((o) => _b.skAddLine(_h, a.x, a.y, b.x, b.y, o));

  @override
  int addCircle(Vec2 c, double r) => _id((o) => _b.skAddCircle(_h, c.x, c.y, r, o));

  @override
  int addArc(Vec2 c, double r, double a0, double a1) => _id((o) => _b.skAddArc(_h, c.x, c.y, r, a0, a1, o));

  @override
  int addArc3pt(Vec2 a, Vec2 mid, Vec2 b) => _id((o) => _b.skAddArc3pt(_h, a.x, a.y, mid.x, mid.y, b.x, b.y, o));

  @override
  List<int> addRect(Vec2 a, Vec2 b) => _ids(4, (o) => _b.skAddRect(_h, a.x, a.y, b.x, b.y, o));

  @override
  List<int> addRectCenter(Vec2 center, Vec2 corner) =>
      _ids(5, (o) => _b.skAddRectCenter(_h, center.x, center.y, corner.x, corner.y, o));

  @override
  List<int> addRect3pt(Vec2 a, Vec2 b, Vec2 c) =>
      _ids(4, (o) => _b.skAddRect3pt(_h, a.x, a.y, b.x, b.y, c.x, c.y, o));

  @override
  List<int> addPolygon(Vec2 center, Vec2 v, int n, {bool inscribed = true}) =>
      _ids(n + 1, (o) => _b.skAddPolygon(_h, center.x, center.y, v.x, v.y, n, inscribed ? 1 : 0, o));

  @override
  List<int> addSlot(Vec2 a, Vec2 b, double width) => _ids(5, (o) => _b.skAddSlot(_h, a.x, a.y, b.x, b.y, width, o));

  @override
  List<int> addArcSlot(Vec2 center, double r, double a0, double a1, double width) =>
      _ids(5, (o) => _b.skAddArcSlot(_h, center.x, center.y, r, a0, a1, width, o));

  List<int> _created(Object? j) => [
        for (final v in ((j as Map?)?['created'] as List? ?? const [])) (v as num).toInt(),
      ];

  @override
  List<int> mirror(List<int> ids, int axisLine) =>
      _with((s) => _created(_core._outJson((o) => _b.skMirror(_h, s.ids(ids), ids.length, axisLine, o))));

  @override
  List<int> patternCircular(List<int> ids, Vec2 center, int count, double angle) => _with((s) => _created(
      _core._outJson((o) => _b.skPatternCircular(_h, s.ids(ids), ids.length, center.x, center.y, count, angle, o))));

  @override
  List<int> patternGrid(List<int> ids, Vec2 d1, int n1, double step1, Vec2 d2, int n2, double step2) =>
      _with((s) => _created(_core._outJson((o) =>
          _b.skPatternGrid(_h, s.ids(ids), ids.length, d1.x, d1.y, n1, step1, d2.x, d2.y, n2, step2, o))));

  @override
  List<int> patternPath(List<int> ids, List<int> path, int count, double spacing, {bool align = false}) =>
      _with((s) => _created(_core._outJson((o) => _b.skPatternPath(
          _h, s.ids(ids), ids.length, s.ids(path), path.length, count, spacing, align ? 1 : 0, o))));

  @override
  Map<String, Object?> trim(int curve, Vec2 at) => _map(_core._outJson((o) => _b.skTrim(_h, curve, at.x, at.y, o)));

  @override
  Map<String, Object?> extend(int curve, Vec2 at) => _map(_core._outJson((o) => _b.skExtend(_h, curve, at.x, at.y, o)));

  @override
  Map<String, Object?> breakAt(int curve, Vec2 at) => _map(_core._outJson((o) => _b.skBreak(_h, curve, at.x, at.y, o)));

  @override
  List<int> filletCorner(int a, int b, double r) => _created(_core._outJson((o) => _b.skFilletCorner(_h, a, b, r, o)));

  @override
  List<int> chamferCorner(int a, int b, double d1, double d2) =>
      _created(_core._outJson((o) => _b.skChamferCorner(_h, a, b, d1, d2, o)));

  @override
  Map<String, Object?> offset(List<int> ids, double dist, Vec2 side) =>
      _with((s) => _map(_core._outJson((o) => _b.skOffset(_h, s.ids(ids), ids.length, dist, side.x, side.y, o))));

  @override
  List<int> transform(List<int> ids, {Vec2 move = const Vec2(0, 0), double angle = 0, Vec2 center = const Vec2(0, 0), double scale = 1, bool copy = false}) =>
      _with((s) {
        final j = _map(_core._outJson((o) => _b.skTransform(
            _h, s.ids(ids), ids.length, move.x, move.y, angle, center.x, center.y, scale, copy ? 1 : 0, o)));
        return [for (final v in ((j[copy ? 'created' : 'moved'] as List?) ?? const [])) (v as num).toInt()];
      });

  Map<String, Object?> _map(Object? j) => j is Map ? j.cast<String, Object?>() : const {};

  @override
  Map<String, Object?> pattern(List<int> ids, int kind, Map<String, Object?> params) => _with((s) => _map(
      _core._outJson((o) => _b.skPattern(_h, s.ids(ids), ids.length, kind, s.str(jsonEncode(params)), o))));

  @override
  Map<String, Object?> patternUpdate(int patternId, Map<String, Object?> patch) =>
      _with((s) => _map(_core._outJson((o) => _b.skPatternUpdate(_h, patternId, s.str(jsonEncode(patch)), o))));

  @override
  List<SkPattern> patterns() {
    final j = _core._outJson((o) => _b.skPatternsJson(_h, o));
    return j is List ? [for (final p in j) SkPattern.fromJson((p as Map).cast())] : const [];
  }

  @override
  void unlinkPattern(int patternId) => _check(_b.skPatternUnlink(_h, patternId));

  @override
  List<int> chain(int id) => _with((s) {
        const cap = 4096;
        final out = s.alloc<Int64>(8 * cap);
        final n = s.i32();
        _check(_b.skChain(_h, id, out, cap, n));
        return List<int>.generate(n.value.clamp(0, cap), (i) => out[i]);
      });

  @override
  void delete(List<int> ids) => _with((s) => _check(_b.skDelete(_h, s.ids(ids), ids.length)));

  @override
  void setConstruction(List<int> ids, bool on) =>
      _with((s) => _check(_b.skSetConstruction(_h, s.ids(ids), ids.length, on ? 1 : 0)));

  @override
  void unexternal(List<int> ids) => _with((s) => _check(_b.skUnexternal(_h, s.ids(ids), ids.length)));

  @override
  void setProjectionPassive(List<int> ids, bool passive) =>
      _with((s) => _check(_b.skSetProjectionPassive(_h, s.ids(ids), ids.length, passive ? 1 : 0)));

  @override
  List<SkProjection> projections() {
    final j = _core._outJson((o) => _b.skProjectionsJson(_h, o));
    return j is List ? [for (final p in j) SkProjection.fromJson((p as Map).cast())] : const [];
  }

  @override
  ReplaceResult replaceRefs(int from, int to) => _with((s) {
        final j = _core._outJson((o) => _b.skReplaceRefs(_h, from, to, o));
        return j is Map ? ReplaceResult.fromJson(j.cast()) : const ReplaceResult([], []);
      });

  @override
  ProjectResult projectEdges(List<String> refs, {bool passive = false}) => _with((s) {
        final arg = passive ? {'refs': refs, 'passive': true} : refs;
        final j = _core._outJson((o) => _b.skProjectEdges(_h, s.str(jsonEncode(arg)), o));
        return j is Map ? ProjectResult.fromJson(j.cast()) : const ProjectResult([], []);
      });

  @override
  int addConstraint(SkConstraintType type, List<int> refs) =>
      _with((s) => _id((o) => _b.skAddConstraint(_h, type.code, s.ids(refs), refs.length, o)));

  @override
  int addDimension(SkConstraintType type, List<int> refs, {String? expr, bool driving = true, required Vec2 label}) =>
      _with((s) => _id((o) => _b.skAddDimension(
          _h, type.code, s.ids(refs), refs.length, s.str(expr), driving ? 1 : 0, label.x, label.y, o)));

  @override
  void setDimensionExpr(int constraintId, String expr) =>
      _with((s) => _check(_b.skSetDimensionExpr(_h, constraintId, s.str(expr))));

  @override
  void setDimensionDriving(int constraintId, bool driving) =>
      _check(_b.skSetDimensionDriving(_h, constraintId, driving ? 1 : 0));

  @override
  void setDimensionLabel(int constraintId, Vec2 at) => _check(_b.skSetDimensionLabel(_h, constraintId, at.x, at.y));

  @override
  void deleteConstraints(List<int> ids) => _with((s) => _check(_b.skDeleteConstraints(_h, s.ids(ids), ids.length)));

  @override
  List<SkConstraintType> applicableConstraints(List<int> ids) => _with((s) {
        const cap = 32;
        final out = s.alloc<Int32>(4 * cap);
        final n = s.i32();
        _check(_b.skApplicable(_h, s.ids(ids), ids.length, out, cap, n));
        return [
          for (var i = 0; i < n.value.clamp(0, cap); i++)
            ...SkConstraintType.values.where((t) => t.code == out[i])
        ];
      });

  @override
  void dragBegin(List<int> ids, Vec2 at) =>
      _with((s) => _check(_b.skDragBegin(_h, s.ids(ids), ids.length, at.x, at.y)));

  @override
  void dragMove(Vec2 at) => _check(_b.skDragMove(_h, at.x, at.y));

  @override
  void dragEnd({bool commit = true}) => _check(_b.skDragEnd(_h, commit ? 1 : 0));

  @override
  Snap snap(Vec2 at, double radius, {Vec2? from, List<int> exclude = const []}) => _with((s) {
        Pointer<Double> fromP = nullptr;
        if (from != null) {
          fromP = s.alloc<Double>(16);
          fromP[0] = from.x;
          fromP[1] = from.y;
        }
        final out = s.alloc<_BsSnap>(sizeOf<_BsSnap>());
        _check(_b.skSnap(_h, at.x, at.y, radius, fromP, exclude.isEmpty ? nullptr : s.ids(exclude),
            exclude.length, out));
        final r = out.ref;
        final kind = r.kind >= 0 && r.kind < SnapKind.values.length ? SnapKind.values[r.kind] : SnapKind.none;
        if (kind == SnapKind.none) return Snap.none;
        return Snap(kind, r.target, Vec2(r.x, r.y));
      });

  @override
  int? applySnap(int pointId, Snap snap) => _with((s) {
        if (snap.isNone) return null;
        final sp = s.alloc<_BsSnap>(sizeOf<_BsSnap>());
        sp.ref
          ..kind = snap.kind.index
          ..target = snap.target
          ..x = snap.at.x
          ..y = snap.at.y;
        final out = s.i64();
        _check(_b.skApplySnap(_h, pointId, sp, out));
        return out.value == 0 ? null : out.value;
      });

  List<int> _pickInto(int Function(Pointer<Int64>, int, Pointer<Int32>) f) => _with((s) {
        const cap = 256;
        final out = s.alloc<Int64>(8 * cap);
        final n = s.i32();
        _check(f(out, cap, n));
        return List<int>.generate(n.value.clamp(0, cap), (i) => out[i]);
      });

  @override
  List<int> pick(Vec2 at, double radius, {int filter = PickFilter.all}) =>
      _pickInto((o, cap, n) => _b.skPick(_h, at.x, at.y, radius, filter, o, cap, n));

  @override
  List<int> pickRect(Vec2 a, Vec2 b, {bool window = true}) =>
      _pickInto((o, cap, n) => _b.skPickRect(_h, a.x, a.y, b.x, b.y, window ? 1 : 0, o, cap, n));

  @override
  List<SkDimensionText> dimensions() => _dims(_core._outJson((o) => _b.skDimensionsJson(_h, o)));

  @override
  List<SkProfile> profiles() => _profiles(_core._outJson((o) => _b.skProfilesJson(_h, o)));

  @override
  String? profileAt(Vec2 at) {
    try {
      final id = _core._outString((o) => _b.skProfileAt(_h, at.x, at.y, o));
      return id.isEmpty ? null : id;
    } on CoreException catch (e) {
      if (e.status == CoreStatus.notFound) return null;
      rethrow;
    }
  }

  @override
  void close({bool commit = true}) {
    final st = _b.sketchClose(_h, commit ? 1 : 0);
    _s = nullptr;
    if (identical(_doc._session, this)) _doc._session = null;
    _check(st);
  }
}

// ---------------------------------------------------------------------------
// Сцена
// ---------------------------------------------------------------------------

/// Сетки — представления поверх памяти ядра (без копирования); живут до
/// [release]. UI держит сцену, пока рисует её, и отпускает при замене.
class FfiScene implements Scene {
  FfiScene._(this._core, this._p) {
    if (_p == nullptr) return;
    version = _b.sceneVersion(_p);
    final m = calloc<_BsBodyMesh>();
    final d = calloc<_BsDatum>();
    final w = calloc<_BsSketchWire>();
    try {
      for (var i = 0, n = _b.sceneBodyCount(_p); i < n; i++) {
        if (_b.sceneBody(_p, i, m) < 0) continue;
        final r = m.ref;
        final colors = _b.sceneBodyTriColors(_p, i);
        Float32List f(Pointer<Float> p, int len) => p == nullptr || len == 0 ? Float32List(0) : p.asTypedList(len);
        bodies.add(BodyMesh(
          bodyId: r.bodyId,
          flags: r.flags,
          colorRgba: r.colorRgba,
          positions: f(r.positions, r.nVertices * 3),
          normals: f(r.normals, r.nVertices * 3),
          indices: r.indices == nullptr ? Uint32List(0) : r.indices.asTypedList(r.nTriangles * 3),
          triFace: r.triFace == nullptr ? Int32List(0) : r.triFace.asTypedList(r.nTriangles),
          edgePositions: f(r.edgePositions, r.nEdgeSegments * 6),
          segEdge: r.segEdge == nullptr ? Int32List(0) : r.segEdge.asTypedList(r.nEdgeSegments),
          nFaces: r.nFaces,
          nEdges: r.nEdges,
          bboxMin: [r.bbox[0], r.bbox[1], r.bbox[2]],
          bboxMax: [r.bbox[3], r.bbox[4], r.bbox[5]],
          triColor: colors == nullptr ? null : colors.asTypedList(r.nTriangles),
        ));
      }
      for (var i = 0, n = _b.sceneDatumCount(_p); i < n; i++) {
        if (_b.sceneDatum(_p, i, d) < 0) continue;
        final r = d.ref;
        final ref = _b.sceneDatumRef(_p, i);
        datums.add(Datum(
          featureId: r.featureId,
          type: r.type,
          flags: r.flags,
          origin: [r.origin[0], r.origin[1], r.origin[2]],
          dir1: [r.dir1[0], r.dir1[1], r.dir1[2]],
          dir2: [r.dir2[0], r.dir2[1], r.dir2[2]],
          size: r.size,
          ref: ref == nullptr ? '' : ref.toDartString(),
        ));
      }
      for (var i = 0, n = _b.sceneSketchCount(_p); i < n; i++) {
        if (_b.sceneSketch(_p, i, w) < 0) continue;
        final r = w.ref;
        sketches.add(SketchWire(
          featureId: r.featureId,
          flags: r.flags,
          positions: r.positions == nullptr ? Float32List(0) : r.positions.asTypedList(r.nSegments * 6),
          segKind: r.segKind == nullptr ? Uint8List(0) : r.segKind.asTypedList(r.nSegments),
        ));
      }
      lights.addAll([
        for (final l in (_core._outJson((o) => _b.sceneLightsJson(_p, o)) as List? ?? const []))
          SceneLight.fromJson((l as Map).cast()),
      ]);
    } finally {
      calloc
        ..free(m)
        ..free(d)
        ..free(w);
    }
  }

  final FfiCore _core;
  _Bs get _b => _core._b;
  _Scene _p;

  @override
  FaceInfo faceInfo(int bodyIndex, int faceIndex) {
    if (_p == nullptr) return const FaceInfo(type: '', planar: false);
    final j = _core._outJson((o) => _b.sceneFaceInfoJson(_p, bodyIndex, faceIndex, o));
    return FaceInfo.fromJson(((j as Map?) ?? const {}).cast());
  }

  @override
  int version = 0;
  @override
  final List<BodyMesh> bodies = [];
  @override
  final List<Datum> datums = [];
  @override
  final List<SketchWire> sketches = [];
  @override
  final List<SceneLight> lights = [];

  @override
  LightTracer? lightTracer() => _p == nullptr ? null : _FfiLightTracer(_core, _p);

  String _ref(_Str p) => p == nullptr ? '' : p.toDartString();

  @override
  String bodyRef(int bodyIndex) => _p == nullptr ? '' : _ref(_b.sceneBodyRef(_p, bodyIndex));

  @override
  String faceRef(int bodyIndex, int faceIndex) => _p == nullptr ? '' : _ref(_b.sceneFaceRef(_p, bodyIndex, faceIndex));

  @override
  String edgeRef(int bodyIndex, int edgeIndex) => _p == nullptr ? '' : _ref(_b.sceneEdgeRef(_p, bodyIndex, edgeIndex));

  @override
  void release() {
    if (_p == nullptr) return;
    // Представления над памятью ядра после этого недействительны.
    bodies.clear();
    sketches.clear();
    _b.sceneRelease(_p);
    _p = nullptr;
  }
}

/// Начало bs_gpu_view: освещённому виду нужны матрица и размер окна.
final class _BsView extends Struct {
  @Array(12)
  external Array<Float> m;
  @Float()
  external double depthMin;
  @Float()
  external double depthMax;
  @Float()
  external double width;
  @Float()
  external double height;
  @Array(3)
  external Array<Float> viewDir;
  @Float()
  external double idCell;
  @Uint32()
  external int fill;
  @Uint32()
  external int sel;
  @Int32()
  external int flat;
}

typedef _LightDone = Void Function(Pointer<Void>, Int64, Int32);

class _FfiLightTracer implements LightTracer {
  _FfiLightTracer(FfiCore core, _Scene scene) : _core = core {
    _call = NativeCallable<_LightDone>.listener(_done)..keepIsolateAlive = false;
    _t = core._b.lightTracerNew(scene);
  }
  final FfiCore _core;
  _Bs get _b => _core._b;
  late final NativeCallable<_LightDone> _call;
  late Pointer<Void> _t;
  int _token = 0;

  /// Незаконченные расчёты: ядро пишет в буфер, пока не ответит.
  final _jobs = <int, (Pointer<Uint8>, int, Completer<Uint8List?>)>{};

  void _done(Pointer<Void> _, int token, int status) {
    final j = _jobs.remove(token);
    if (j == null) return;
    final (buf, n, done) = j;
    done.complete(status == 0 ? Uint8List.fromList(buf.asTypedList(n)) : null);
    malloc.free(buf);
    if (_t == nullptr && _jobs.isEmpty) _call.close();
  }

  @override
  Future<Uint8List?> render({
    required List<double> m,
    required double width,
    required double height,
    required int w,
    required int h,
    bool fast = false,
    List<String> selected = const [],
  }) {
    if (_t == nullptr) return Future.value();
    final n = w * h * 4;
    return _with((s) {
      _core._check(_b.lightTracerOptions(_t, s.str(jsonEncode({'selected': selected}))));
      final v = s.alloc<_BsView>(sizeOf<_BsView>());
      for (var i = 0; i < 12; i++) {
        v.ref.m[i] = m[i];
      }
      v.ref
        ..width = width
        ..height = height;
      final buf = malloc<Uint8>(n);
      final token = ++_token;
      final done = Completer<Uint8List?>();
      _jobs[token] = (buf, n, done);
      final st = _b.lightTracerStart(_t, v, w, h, fast ? 0 : 1, buf, _call.nativeFunction, nullptr, token);
      if (st < 0) {
        _jobs.remove(token);
        malloc.free(buf);
        _core._check(st);
      }
      return done.future;
    });
  }

  @override
  void dispose() {
    if (_t == nullptr) return;
    final t = _t;
    _t = nullptr;
    _b.lightTracerFree(t); // ответы на отменённые расчёты уже в очереди
    if (_jobs.isEmpty) _call.close();
  }
}

final class _BsShadowInfo extends Struct {
  @Array(12)
  external Array<Double> plane;
  @Array(4)
  external Array<Double> rect;
  @Int32()
  external int w;
  @Int32()
  external int h;
  external Pointer<Float> lux;
  external Pointer<Float> openLux;
  external Pointer<Utf8> outlineJson;
}

/// Расчёт тени в фоне: (статус, ошибка, карта).
(int, String, ShadowMap?) _shadowInIsolate(String libPath, int sceneAddr, String json) {
  final l = DynamicLibrary.open(libPath);
  final compute = l.lookupFunction<Int32 Function(_Scene, _Str, Pointer<Pointer<Void>>),
      int Function(_Scene, _Str, Pointer<Pointer<Void>>)>('bs_shadow_compute');
  final get = l.lookupFunction<Int32 Function(Pointer<Void>, Pointer<_BsShadowInfo>),
      int Function(Pointer<Void>, Pointer<_BsShadowInfo>)>('bs_shadow_get');
  final free = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('bs_shadow_free');
  final lastError = l.lookupFunction<_Str Function(), _Str Function()>('bs_last_error_json');
  final req = json.toNativeUtf8(allocator: calloc);
  final out = calloc<Pointer<Void>>();
  final info = calloc<_BsShadowInfo>();
  try {
    var st = compute(Pointer<Void>.fromAddress(sceneAddr), req, out);
    if (st >= 0) st = get(out.value, info);
    if (st < 0) {
      final e = lastError();
      return (st, e == nullptr ? '' : e.toDartString(), null);
    }
    final r = info.ref, n = r.w * r.h;
    List<double> v(int k) => [for (var i = 0; i < 3; i++) r.plane[k + i]];
    Float32List f(Pointer<Float> p) => p == nullptr ? Float32List(0) : Float32List.fromList(p.asTypedList(n));
    return (
      st,
      '',
      ShadowMap(
        plane: LightPlane(v(0), v(3), v(6)),
        rect: [for (var i = 0; i < 4; i++) r.rect[i]],
        w: r.w,
        h: r.h,
        lux: f(r.lux),
        openLux: f(r.openLux),
        outlines: r.outlineJson == nullptr
            ? const []
            : [for (final o in jsonDecode(r.outlineJson.toDartString()) as List) (o as Map).cast()],
      ),
    );
  } finally {
    if (out.value != nullptr) free(out.value);
    calloc
      ..free(req)
      ..free(out)
      ..free(info);
  }
}

/// Фоновое открытие: (статус, адрес документа, флаги, текст ошибки).
(int, int, int, String) _openInIsolate(String libPath, String path) {
  final l = DynamicLibrary.open(libPath);
  final open = l.lookupFunction<Int32 Function(_Str, Pointer<_Doc>, Pointer<Uint32>),
      int Function(_Str, Pointer<_Doc>, Pointer<Uint32>)>('bs_doc_open');
  final lastError = l.lookupFunction<_Str Function(), _Str Function()>('bs_last_error_json');
  final p = path.toNativeUtf8(allocator: calloc);
  final out = calloc<_Doc>();
  final flags = calloc<Uint32>();
  try {
    final st = open(p, out, flags);
    if (st < 0) {
      final e = lastError();
      return (st, 0, 0, e == nullptr ? '' : e.toDartString());
    }
    return (st, out.value.address, flags.value, '');
  } finally {
    calloc
      ..free(p)
      ..free(out)
      ..free(flags);
  }
}

/// Фоновое сохранение (bs_doc_save / bs_doc_save_recovery): (статус, ошибка).
(int, String) _saveInIsolate(String libPath, String fn, int docAddr, String path) {
  final l = DynamicLibrary.open(libPath);
  final save = l.lookupFunction<Int32 Function(_Doc, _Str), int Function(_Doc, _Str)>(fn);
  final lastError = l.lookupFunction<_Str Function(), _Str Function()>('bs_last_error_json');
  final p = path.toNativeUtf8(allocator: calloc);
  try {
    final st = save(Pointer<Void>.fromAddress(docAddr), p);
    if (st < 0) {
      final e = lastError();
      return (st, e == nullptr ? '' : e.toDartString());
    }
    return (st, '');
  } finally {
    calloc.free(p);
  }
}

void _closeInIsolate(String libPath, int docAddr) {
  final l = DynamicLibrary.open(libPath);
  final close = l.lookupFunction<Void Function(_Doc), void Function(_Doc)>('bs_doc_close');
  close(Pointer<Void>.fromAddress(docAddr));
}

/// Выполняется в фоновом изоляте: своя загрузка библиотеки (тот же образ в
/// процессе), вызов bs_view_project и чтение ошибки в этом же потоке.
(int, String) _viewProjectInIsolate(String libPath, int docAddr, String json) {
  final l = DynamicLibrary.open(libPath);
  final project = l.lookupFunction<Int32 Function(_Doc, _Str, _OutStr), int Function(_Doc, _Str, _OutStr)>(
      'bs_view_project');
  final lastError = l.lookupFunction<_Str Function(), _Str Function()>('bs_last_error_json');
  final free = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('bs_free');
  final req = json.toNativeUtf8(allocator: calloc);
  final out = calloc<Pointer<Utf8>>();
  try {
    final st = project(Pointer<Void>.fromAddress(docAddr), req, out);
    if (st < 0) {
      final e = lastError();
      return (st, e == nullptr ? '' : e.toDartString());
    }
    final p = out.value;
    if (p == nullptr) return (st, '{}');
    try {
      return (st, p.toDartString());
    } finally {
      free(p.cast());
    }
  } finally {
    calloc
      ..free(req)
      ..free(out);
  }
}

// ---------------------------------------------------------------------------
// Картинки (0.33)
// ---------------------------------------------------------------------------

typedef _Img = Pointer<Void>;

class _PicFns {
  _PicFns(DynamicLibrary l)
      : openRgba = l.lookupFunction<_Img Function(Pointer<Uint8>, Int32, Int32),
            _Img Function(Pointer<Uint8>, int, int)>('bs_image_open_rgba'),
        openSvg = l.lookupFunction<_Img Function(_Str, Int64), _Img Function(_Str, int)>('bs_image_open_svg'),
        close = l.lookupFunction<Void Function(_Img), void Function(_Img)>('bs_image_close'),
        info = l.lookupFunction<Int32 Function(_Img, _OutStr), int Function(_Img, _OutStr)>('bs_image_info_json'),
        set = l.lookupFunction<Int32 Function(_Sk, _Img, _Str, Int64, _OutStr),
            int Function(_Sk, _Img, _Str, int, _OutStr)>('bs_sk_picture_set'),
        list = l.lookupFunction<Int32 Function(_Sk, _OutStr), int Function(_Sk, _OutStr)>('bs_sk_pictures_json'),
        unlink = l.lookupFunction<Int32 Function(_Sk, Int64), int Function(_Sk, int)>('bs_sk_picture_unlink'),
        images = l.lookupFunction<Int32 Function(_Doc, _Str, Int64, _OutStr),
            int Function(_Doc, _Str, int, _OutStr)>('bs_doc_images_json');

  final _Img Function(Pointer<Uint8>, int, int) openRgba;
  final _Img Function(_Str, int) openSvg;
  final void Function(_Img) close;
  final int Function(_Img, _OutStr) info;
  final int Function(_Sk, _Img, _Str, int, _OutStr) set;
  final int Function(_Sk, _OutStr) list;
  final int Function(_Sk, int) unlink;
  final int Function(_Doc, _Str, int, _OutStr) images;
}

class _FfiPicture implements CorePicture {
  _FfiPicture(this._core, this._p) {
    if (_p == nullptr) throw _core._error(CoreStatus.invalidArg.code);
    info = PictureInfo.fromJson((_core._outJson((o) => _core._pic.info(_p, o)) as Map).cast());
  }
  final FfiCore _core;
  _Img _p;
  int _inflight = 0;
  bool _closing = false;

  _Img get _h => _p == nullptr ? throw StateError('Картинка закрыта') : _p;

  @override
  late final PictureInfo info;

  @override
  Future<PictureTrace> trace(Map<String, Object?> options) async {
    final addr = _h.address, lib = _core._libPath, text = jsonEncode(options);
    _inflight++;
    try {
      final (status, err, out) = await Isolate.run(() => _traceInIsolate(lib, addr, text));
      if (out == null) throw _core._errorFromJson(status, err);
      return out;
    } finally {
      _inflight--;
      if (_closing) close();
    }
  }

  /// Обводка в фоне держит картинку: закрывается, когда она закончится.
  @override
  void close() {
    _closing = true;
    if (_inflight > 0 || _p == nullptr) return;
    _core._pic.close(_p);
    _p = nullptr;
  }
}

(int, String, PictureTrace?) _traceInIsolate(String libPath, int addr, String json) {
  final l = DynamicLibrary.open(libPath);
  final trace = l.lookupFunction<Int32 Function(_Img, _Str, _OutStr), int Function(_Img, _Str, _OutStr)>(
      'bs_image_trace_json');
  final lastError = l.lookupFunction<_Str Function(), _Str Function()>('bs_last_error_json');
  final free = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('bs_free');
  return _with((s) {
    final out = s.outStr();
    final st = trace(Pointer<Void>.fromAddress(addr), s.str(json), out);
    if (st < 0 || out.value == nullptr) {
      final e = lastError();
      return (st, e == nullptr ? '' : e.toDartString(), null);
    }
    try {
      return (st, '', PictureTrace.fromJson((jsonDecode(out.value.toDartString()) as Map).cast()));
    } finally {
      free(out.value.cast());
    }
  });
}
