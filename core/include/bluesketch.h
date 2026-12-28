/*
 * BlueSketch core — public C ABI (consumed by Flutter via dart:ffi).
 *
 * Source of truth for signatures. Semantics, JSON schemas and threading rules:
 * docs/ffi-api.md. Any change here bumps BS_API_VERSION and is announced.
 *
 * Conventions (short form, see docs for details):
 *  - Every function returning int32_t returns a bs_status (0 = OK, <0 = error).
 *    On error, bs_last_error_json() describes it (thread-local).
 *  - Input strings: UTF-8, NUL-terminated. Output strings (char**): allocated by
 *    the core, free with bs_free().
 *  - Ids are int64_t, 0 = "none". Ids are never reused within a document.
 *  - Numbers crossing the ABI are in millimetres and radians. Expressions
 *    (strings) carry their own units.
 */
#ifndef BLUESKETCH_H
#define BLUESKETCH_H

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#  if defined(BS_BUILDING_DLL)
#    define BS_API __declspec(dllexport)
#  else
#    define BS_API __declspec(dllimport)
#  endif
#else
#  define BS_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* ------------------------------------------------------------------ */
/* Version, library lifetime, errors, memory                           */
/* ------------------------------------------------------------------ */

#define BS_API_VERSION_MAJOR 0
#define BS_API_VERSION_MINOR 36
#define BS_API_VERSION_PATCH 0
/* major*10000 + minor*100 + patch */
BS_API int32_t bs_api_version(void);

typedef enum bs_status_e {
  BS_OK = 0,
  BS_ERR_INVALID_ARG = -1,      /* null handle, bad enum, bad JSON shape */
  BS_ERR_NOT_FOUND = -2,        /* id / name / file does not exist */
  BS_ERR_PARSE = -3,            /* expression or JSON syntax error (pos/len in error json) */
  BS_ERR_UNITS = -4,            /* dimension mismatch: mm + deg, length where angle expected */
  BS_ERR_CYCLE = -5,            /* circular parameter reference */
  BS_ERR_FORWARD_REF = -6,      /* reference to something later in the timeline */
  BS_ERR_NAME_TAKEN = -7,       /* parameter/feature name already used or invalid */
  BS_ERR_IN_USE = -8,           /* delete refused: still referenced (usages in error json) */
  BS_ERR_OVERCONSTRAINED = -9,  /* constraint rejected: conflicts (ids in error json) */
  BS_ERR_REDUNDANT = -10,       /* constraint rejected: already implied */
  BS_ERR_SOLVE_FAILED = -11,    /* solver did not converge; geometry left at last good state */
  BS_ERR_DEPENDENCY = -12,      /* timeline move would break back-references */
  BS_ERR_IO = -13,              /* file read/write failure */
  BS_ERR_FORMAT = -14,          /* not a .bsk / corrupt / unsupported */
  BS_ERR_READ_ONLY = -15,       /* document opened read-only (newer format) */
  BS_ERR_NO_3D = -16,           /* 3D module (OCCT) unavailable on this build/device */
  BS_ERR_BUSY = -17,            /* e.g. sketch already open for editing */
  BS_ERR_CANCELLED = -18,
  BS_ERR_STATE = -19,           /* call not valid in current state (drag not active, ...) */
  BS_ERR_INTERNAL = -100
} bs_status_e;

/* Optional; call once at startup. config_json may be NULL. Keys:
 *  {"cache_dir": "/data/.../cache", "threads": 0 (=auto), "low_memory": false,
 *   "log_level": "info"}  */
BS_API int32_t bs_init(const char* config_json);
BS_API void bs_shutdown(void);

/* Error of the last failing call on THIS thread. Owned by the core, valid
 * until the next bs_* call on this thread. Never NULL ("" if no error).
 * JSON: {"code":-3,"message":"...","pos":5,"len":2,"items":[...]} */
BS_API const char* bs_last_error_json(void);
/* Plain human-readable message (same lifetime rules). */
BS_API const char* bs_last_error_message(void);

/* Frees any char* / uint8_t* buffer returned through an out-parameter. */
BS_API void bs_free(void* p);

/* Android onTrimMemory / low RAM: 0 = normal, 1 = moderate, 2 = critical. */
BS_API void bs_trim_memory(int32_t level);
BS_API void bs_set_low_memory_mode(int32_t on);

/* Is the 3D module (OCCT) available? The first call loads it (dlopen of
 * libbs_occt next to libbluesketch, ~50-200 ms); later calls are free.
 * Call it once after bs_init, off the UI frame if possible. */
BS_API int32_t bs_has_3d(void);

/* ------------------------------------------------------------------ */
/* Events (core -> UI). Delivered from core threads.                   */
/* Dart: NativeCallable<...>.listener                                  */
/* ------------------------------------------------------------------ */

typedef enum bs_event_e {
  BS_EV_DOC_CHANGED = 1,         /* a = doc revision. Timeline/params/undo state changed */
  BS_EV_RECOMPUTE_STARTED = 2,   /* a = doc revision being computed */
  BS_EV_RECOMPUTE_PROGRESS = 3,  /* a = feature id just finished, b = done count | (total << 32) */
  BS_EV_RECOMPUTE_DONE = 4,      /* a = scene version published, b = bs_status of whole run */
  BS_EV_SCENE_UPDATED = 5,       /* a = scene version (also for intermediate/preview scenes) */
  BS_EV_JOB_PROGRESS = 6,        /* a = job id, b = permille 0..1000 */
  BS_EV_JOB_DONE = 7,            /* a = job id, b = bs_status */
  BS_EV_PREVIEW_DONE = 8,        /* a = preview token, b = bs_status */
  BS_EV_LOG = 9                  /* a = level; message via bs_last_log_line() (debug only) */
} bs_event_e;

/* doc_id = bs_doc_id(doc) of the source document (0 for global events). */
typedef void (*bs_event_cb)(void* user, int32_t event, int64_t doc_id, int64_t a, int64_t b);

/* One global callback; pass NULL to remove. */
BS_API void bs_set_event_callback(bs_event_cb cb, void* user);

/* ------------------------------------------------------------------ */
/* Document & file                                                     */
/* ------------------------------------------------------------------ */

typedef struct bs_doc bs_doc;

/* options_json may be NULL: {"name":"Bracket","units":"mm"|"cm"|"m"|"in"} */
BS_API bs_doc* bs_doc_new(const char* options_json);
BS_API void bs_doc_close(bs_doc* doc);
BS_API int64_t bs_doc_id(bs_doc* doc);
BS_API uint64_t bs_doc_revision(bs_doc* doc);

/* Open flags (out_flags of bs_doc_open*) */
#define BS_OPEN_READ_ONLY_NEWER 1u /* file from newer format: opened read-only */
#define BS_OPEN_CACHE_USED 2u      /* meshes from cache shown before recompute */
#define BS_OPEN_RECOVERED 4u       /* opened from a recovery file */
#define BS_OPEN_MIGRATED 8u        /* old format migrated on load */

BS_API int32_t bs_doc_open(const char* path, bs_doc** out_doc, uint32_t* out_flags);
BS_API int32_t bs_doc_open_buffer(const uint8_t* data, size_t len, bs_doc** out_doc,
                                  uint32_t* out_flags);
/* Atomic save (temp file + fsync + rename). Clears dirty flag. */
BS_API int32_t bs_doc_save(bs_doc* doc, const char* path);
/* For Android SAF: serialize to memory. Free *out_data with bs_free. */
BS_API int32_t bs_doc_save_buffer(bs_doc* doc, uint8_t** out_data, size_t* out_len);
/* Recovery autosave: does not clear dirty flag. */
BS_API int32_t bs_doc_save_recovery(bs_doc* doc, const char* path);
/* Undo history in .bsk (API 0.8): bs_doc_save / save_buffer / save_recovery
 * store the last `steps` undo and redo steps (default 50, 0 = none) in the
 * entry history/undo.json; bs_doc_open restores them, so undo works across
 * app restarts. Sketch-session undo is not stored (commit the session first). */
BS_API int32_t bs_doc_set_history_limit(bs_doc* doc, int32_t steps);
BS_API int32_t bs_doc_is_dirty(bs_doc* doc);
/* PNG bytes rendered by UI; stored as thumbnail.png on next save. */
BS_API int32_t bs_doc_set_thumbnail_png(bs_doc* doc, const uint8_t* png, size_t len);
/* Extra .bsk records owned by the UI (drawing sheets, saved sections, UI
 * state). Names must start with "drawings/", "sections/" or "ui/"; saved with
 * the document, kept as-is, not part of undo. Setting marks the doc dirty.
 * data == NULL && len == 0 deletes the record. */
BS_API int32_t bs_doc_set_entry(bs_doc* doc, const char* name, const uint8_t* data, size_t len);
/* Copy of a record (free with bs_free). BS_ERR_NOT_FOUND if absent. */
BS_API int32_t bs_doc_get_entry(bs_doc* doc, const char* name, uint8_t** out_data, size_t* out_len);
/* JSON array of {"name","size"} for records whose name starts with prefix (NULL = all UI records). */
BS_API int32_t bs_doc_list_entries(bs_doc* doc, const char* prefix, char** out_json);
/* Document info JSON: {"name","units","format_version","app_version",...} */
BS_API int32_t bs_doc_info_json(bs_doc* doc, char** out_json);
BS_API int32_t bs_doc_set_info_json(bs_doc* doc, const char* patch_json);

/* Read a .bsk header without opening it (project library list). */
BS_API int32_t bs_file_peek_json(const char* path, char** out_json);
/* Extract thumbnail.png from a .bsk (BS_ERR_NOT_FOUND if none). */
BS_API int32_t bs_file_thumbnail(const char* path, uint8_t** out_png, size_t* out_len);

/* ------------------------------------------------------------------ */
/* Undo / redo                                                         */
/* ------------------------------------------------------------------ */

/* While a sketch editing session is open, document undo/redo return
 * BS_ERR_BUSY: use bs_sketch_undo/redo instead. */
BS_API int32_t bs_doc_undo(bs_doc* doc);
BS_API int32_t bs_doc_redo(bs_doc* doc);
/* {"can_undo":true,"can_redo":false,"undo_label":"Extrude","redo_label":null} */
BS_API int32_t bs_doc_undo_state_json(bs_doc* doc, char** out_json);
/* Group several edits into one undo step. Nestable. */
BS_API int32_t bs_doc_begin_group(bs_doc* doc, const char* label);
BS_API int32_t bs_doc_end_group(bs_doc* doc);

/* ------------------------------------------------------------------ */
/* Timeline & features                                                 */
/* ------------------------------------------------------------------ */

/* Full timeline JSON (schema in docs). */
BS_API int32_t bs_doc_timeline_json(bs_doc* doc, char** out_json);
/* Rollback marker: index of the last active feature; -1 = end of timeline. */
BS_API int32_t bs_doc_set_rollback(bs_doc* doc, int32_t index);

/* Adds a feature right after the rollback marker. type: "sketch",
 * "extrude", "revolve", "fillet", "chamfer", "boolean", "plane", "axis",
 * "point", "move_body", "split_body", "delete_body". */
BS_API int32_t bs_feature_add(bs_doc* doc, const char* type, const char* params_json,
                              int64_t* out_feature_id);
/* Partial update: only keys present in params_json change. */
BS_API int32_t bs_feature_update(bs_doc* doc, int64_t feature_id, const char* params_json);
BS_API int32_t bs_feature_get_json(bs_doc* doc, int64_t feature_id, char** out_json);
BS_API int32_t bs_feature_delete(bs_doc* doc, int64_t feature_id);
BS_API int32_t bs_feature_rename(bs_doc* doc, int64_t feature_id, const char* name);
BS_API int32_t bs_feature_suppress(bs_doc* doc, int64_t feature_id, int32_t suppressed);
/* Show / hide a feature's output in the scene (API 0.10): its body (body id =
 * feature id), sketch wires or datum. Display only: the model, references and
 * recompute are unaffected. One undo step; saved in .bsk; "visible" in the
 * timeline JSON. Setting the current value is a no-op (no undo step). */
BS_API int32_t bs_feature_set_visible(bs_doc* doc, int64_t feature_id, int32_t visible);
/* References of a feature (API 0.22): state of every sketch:/face:/edge:/vertex:
 * ref in its params after the last recompute: [{"path": JSON pointer, "ref",
 * "state": "ok"|"healed"|"broken"|"unknown", "now": ref (healed: what it found)}].
 * Broken refs are the ones the user has to pick again. */
BS_API int32_t bs_feature_refs_json(bs_doc* doc, int64_t feature_id, char** out_json);
/* Re-point a reference (API 0.22): every occurrence of old_ref in the params of
 * feature_id (0 = all features) becomes new_ref; new_ref "" or NULL removes it
 * from lists. One undo step. *out_count (may be NULL) = occurrences replaced
 * (0: nothing changed, no undo step). BS_ERR_FORWARD_REF if new_ref points to a
 * later feature. */
BS_API int32_t bs_feature_replace_ref(bs_doc* doc, int64_t feature_id, const char* old_ref,
                                      const char* new_ref, int32_t* out_count);
/* BS_ERR_DEPENDENCY if the move breaks back-references (blockers in error json). */
BS_API int32_t bs_feature_move(bs_doc* doc, int64_t feature_id, int32_t new_index);
/* Allowed index range for a drag in the timeline: [*out_min, *out_max]. */
BS_API int32_t bs_feature_move_range(bs_doc* doc, int64_t feature_id, int32_t* out_min,
                                     int32_t* out_max);

/* Lightweight preview while the user drags a manipulator. Non-blocking.
 * replace_feature_id != 0: preview an edit of that feature instead of a new one.
 * Each call supersedes (cancels) the previous preview. Result arrives as a
 * scene with BS_BODY_PREVIEW bodies + BS_EV_PREVIEW_DONE. */
BS_API int32_t bs_preview(bs_doc* doc, const char* type, const char* params_json,
                          int64_t replace_feature_id, int64_t* out_token);
BS_API int32_t bs_preview_clear(bs_doc* doc);

/* ------------------------------------------------------------------ */
/* Parameters & expressions                                            */
/* ------------------------------------------------------------------ */

typedef enum bs_dim_e { BS_DIM_NONE = 0, BS_DIM_LENGTH = 1, BS_DIM_ANGLE = 2, BS_DIM_ANY = -1 } bs_dim_e;

typedef struct bs_value {
  double value;  /* mm for length, rad for angle */
  int32_t dim;   /* bs_dim_e */
  int32_t _pad;
} bs_value;

/* All parameters (user + dimension + feature): schema in docs. */
BS_API int32_t bs_params_json(bs_doc* doc, char** out_json);
BS_API int32_t bs_param_add(bs_doc* doc, const char* name, const char* expr,
                            const char* comment, int64_t* out_param_id);
BS_API int32_t bs_param_set_expr(bs_doc* doc, int64_t param_id, const char* expr);
BS_API int32_t bs_param_rename(bs_doc* doc, int64_t param_id, const char* new_name);
BS_API int32_t bs_param_set_comment(bs_doc* doc, int64_t param_id, const char* comment);
/* force=0: BS_ERR_IN_USE if referenced. force=1: references are replaced by
 * the parameter's current value (as an expression literal). */
BS_API int32_t bs_param_delete(bs_doc* doc, int64_t param_id, int32_t force);
BS_API int32_t bs_param_usages_json(bs_doc* doc, int64_t param_id, char** out_json);
BS_API int32_t bs_param_find(bs_doc* doc, const char* name, int64_t* out_param_id);

/* Evaluate/validate an expression as if typed into a field of
 * context_feature_id (0 = end of timeline; references after it are
 * BS_ERR_FORWARD_REF). expected_dim: bs_dim_e (BS_DIM_ANY = no check).
 * A bare number gets the default unit of expected_dim (document units / deg). */
BS_API int32_t bs_expr_eval(bs_doc* doc, const char* expr, int64_t context_feature_id,
                            int32_t expected_dim, bs_value* out_value);
/* Format a value for display in document units: "25 mm", "45°". */
BS_API int32_t bs_format_value(bs_doc* doc, double value, int32_t dim, char** out_text);

/* ------------------------------------------------------------------ */
/* Sketch editing session                                              */
/* ------------------------------------------------------------------ */

typedef struct bs_sketch bs_sketch;

/* Opens a sketch feature for editing (one at a time per document).
 * Downstream features are not recomputed until bs_sketch_close. */
BS_API int32_t bs_sketch_open(bs_doc* doc, int64_t sketch_feature_id, bs_sketch** out_sketch);
/* commit=1: one document undo step + recompute downstream. commit=0: discard. */
BS_API int32_t bs_sketch_close(bs_sketch* sk, int32_t commit);
/* Sketch plane in world space: origin[3], x_dir[3], y_dir[3], normal[3]. */
BS_API int32_t bs_sketch_plane(bs_sketch* sk, double out12[12]);
/* Undo inside the editing session. */
BS_API int32_t bs_sketch_undo(bs_sketch* sk);
BS_API int32_t bs_sketch_redo(bs_sketch* sk);
BS_API int32_t bs_sketch_undo_state(bs_sketch* sk, int32_t* can_undo, int32_t* can_redo);

/* Entity types */
typedef enum bs_sk_entity_type_e {
  BS_SK_POINT = 1,
  BS_SK_LINE = 2,
  BS_SK_CIRCLE = 3,
  BS_SK_ARC = 4,
  BS_SK_ELLIPSE = 5,      /* 0.17: pts[0] centre; g: cx, cy, a (major), b (minor), rot (major axis angle) */
  BS_SK_SPLINE = 6,       /* 0.17: B-spline, poles are sketch points (bs_sk_curves_json); pts[0], pts[1]: ends */
  BS_SK_ELLIPSE_ARC = 7   /* 0.17: pts centre, start, end; g: cx, cy, a, b, rot, t0 (t1 in bs_sk_curves_json) */
} bs_sk_entity_type_e;

/* Fixed ids of built-in reference entities (always present, read-only). */
#define BS_SK_ORIGIN ((int64_t)-1)
#define BS_SK_H_AXIS ((int64_t)-2)
#define BS_SK_V_AXIS ((int64_t)-3)

/* Entity flags */
#define BS_SKE_CONSTRUCTION 1u
#define BS_SKE_FULLY_CONSTRAINED 2u
#define BS_SKE_EXTERNAL 4u    /* projected from model / reference axis; read-only */
#define BS_SKE_CONFLICT 8u    /* involved in a conflicting constraint set */
#define BS_SKE_FIXED 16u      /* has a Fix constraint */
#define BS_SKE_DEPENDENT 32u  /* point owned by a curve (line end, arc center ...) */
#define BS_SKE_MERGED 64u     /* point joined to another by COINCIDENT (0.25): not drawn, not picked;
                                 the group is shown and picked as one point */
#define BS_SKE_BROKEN 128u    /* 0.27: projection whose model edge is gone; kept in place (fixed) because
                                 something refers to it. bs_sk_unexternal / bs_sk_replace_refs fix it */
#define BS_SKE_PASSIVE 256u   /* 0.29: dashed projection: kept for constraints and snaps, not in profiles.
                                 Projections without it (solid) bound regions like ordinary curves */

#define BS_SKE_PICTURE 512u   /* 0.35: contour of an imported picture (bs_sk_picture_set): moves only as a whole */

BS_API int32_t bs_sk_add_point(bs_sketch* sk, double x, double y, int64_t* out_id);
/* Creates a line plus its two endpoint POINT entities. */
BS_API int32_t bs_sk_add_line(bs_sketch* sk, double x1, double y1, double x2, double y2,
                              int64_t* out_id);
BS_API int32_t bs_sk_add_circle(bs_sketch* sk, double cx, double cy, double r, int64_t* out_id);
/* CCW arc from angle a0 to a1 (radians). */
BS_API int32_t bs_sk_add_arc(bs_sketch* sk, double cx, double cy, double r, double a0, double a1,
                             int64_t* out_id);
/* Ellipse (0.17): centre, end of the major radius (mx, my) -> a and axis angle, minor radius b.
 * Also creates two construction lines, the major and minor axes (internally aligned): their
 * lengths are the diameters, so put dimensions / H / V on them. out[3] = ellipse, major, minor. */
BS_API int32_t bs_sk_add_ellipse(bs_sketch* sk, double cx, double cy, double mx, double my, double b, int64_t out[3]);
/* Elliptic arc: same plus parametric angles t0 -> t1 (CCW): point(t) = c + a cos t * u + b sin t * v,
 * u = major axis direction, v = u turned +90 deg. */
BS_API int32_t bs_sk_add_ellipse_arc(bs_sketch* sk, double cx, double cy, double mx, double my, double b, double t0,
                                     double t1, int64_t out[3]);
/* Spline through n points xy[2n] (fit != 0: interpolating; inner points become sketch points on the
 * curve and can be dragged) or with these control points (fit = 0). Degree min(3, n-1), clamped.
 * out_json: {"spline": id, "poles": [point ids], "fit_points": [point ids] (fit only)} */
BS_API int32_t bs_sk_add_spline(bs_sketch* sk, const double* xy, int32_t n, int32_t fit, char** out_json);
/* Conic curve p0 -> p1 with apex a (intersection of the end tangents), rho in (0, 1):
 * < 0.5 elliptic, 0.5 parabola, > 0.5 hyperbolic. A rational quadratic spline. out_json as above. */
BS_API int32_t bs_sk_add_conic(bs_sketch* sk, double x0, double y0, double x1, double y1, double ax, double ay,
                               double rho, char** out_json);
/* Blend curve: smooth cubic between the end of curve c1 nearest (x1, y1) and the end of c2 nearest
 * (x2, y2) (lines, arcs, elliptic arcs, splines); COINCIDENT + TANGENT at both ends. */
BS_API int32_t bs_sk_add_blend(bs_sketch* sk, int64_t c1, double x1, double y1, int64_t c2, double x2, double y2,
                               char** out_json);
/* Ellipses and splines for drawing: [{"id","type":"ellipse"|"ellipse_arc"|"spline", "poly":[x,y,...],
 * ellipse: "center":[x,y],"a","b","rot","t0","t1"; spline: "poles","weights","knots","mults","degree"}] */
BS_API int32_t bs_sk_curves_json(bs_sketch* sk, char** out_json);
BS_API int32_t bs_sk_add_arc_3pt(bs_sketch* sk, double x1, double y1, double xm, double ym,
                                 double x2, double y2, int64_t* out_id);
/* Axis-aligned rectangle from two corners: 4 lines, 4 coincident +
 * 2 horizontal + 2 vertical constraints. out_ids[4]: bottom, right, top, left. */
BS_API int32_t bs_sk_add_rect(bs_sketch* sk, double x1, double y1, double x2, double y2,
                              int64_t out_ids[4]);
/* Deletes entities (and constraints referencing them; endpoints of deleted curves). */
/* Rectangle by center and corner: 4 lines + H/V/coincident constraints +
 * construction diagonal with a center point at its midpoint.
 * out_ids[5]: bottom, right, top, left, center point. */
BS_API int32_t bs_sk_add_rect_center(bs_sketch* sk, double cx, double cy, double corner_x,
                                     double corner_y, int64_t out_ids[5]);
/* Rotated rectangle: first edge (x1,y1)-(x2,y2), (x3,y3) sets the width.
 * 4 lines + coincident + 2 parallel + 1 perpendicular. out_ids[4] in edge order. */
BS_API int32_t bs_sk_add_rect_3pt(bs_sketch* sk, double x1, double y1, double x2, double y2,
                                  double x3, double y3, int64_t out_ids[4]);
/* Regular polygon (API 0.8): n sides (3..64), equal-length lines with a
 * construction circle at (cx,cy). inscribed=1: (vx,vy) is a vertex (vertices
 * on the circle); inscribed=0: (vx,vy) is the midpoint of the first side
 * (sides tangent to the circle). out_ids capacity n+1: n lines (CCW), then
 * the circle. 4 DOF: centre, size, rotation. */
BS_API int32_t bs_sk_add_polygon(bs_sketch* sk, double cx, double cy, double vx, double vy, int32_t n,
                                 int32_t inscribed, int64_t* out_ids);
/* Straight slot by its two centre points and width. Tangent lines + arcs,
 * construction centre line, equal radii. 5 DOF.
 * out_ids[5]: line, arc at p2, line, arc at p1, centre line (construction). */
BS_API int32_t bs_sk_add_slot(bs_sketch* sk, double x1, double y1, double x2, double y2, double width,
                              int64_t out_ids[5]);
/* Arc slot: centre arc (cx,cy,r) CCW from a0 to a1 (radians), width.
 * out_ids[5]: outer arc, cap at a1, inner arc, cap at a0, centre arc (construction). 6 DOF. */
BS_API int32_t bs_sk_add_arc_slot(bs_sketch* sk, double cx, double cy, double r, double a0, double a1,
                                  double width, int64_t out_ids[5]);
/* Mirror copies about a line (sketch line or BS_SK_H_AXIS / BS_SK_V_AXIS),
 * linked by symmetric constraints: copies follow the originals.
 * out_json (may be NULL): {"created":[ids],"map":[[src,copy],...]} */
BS_API int32_t bs_sk_mirror(bs_sketch* sk, const int64_t* ids, int32_t n, int64_t axis_line,
                            char** out_json);
/* Circular pattern around (cx,cy): count instances incl. the original over
 * `angle` radians (2*pi = full circle, evenly spaced; otherwise first and last
 * at the ends). Copies keep the selection's own constraints; dimensions are
 * copied as expressions of the source dimension (copies follow sizes).
 * out_json: {"created":[ids],"copies":[[ids in selection order] per instance]} */
BS_API int32_t bs_sk_pattern_circular(bs_sketch* sk, const int64_t* ids, int32_t n, double cx, double cy,
                                      int32_t count, double angle, char** out_json);
/* Grid (rectangular) pattern: n1 instances along (dx1,dy1) every step1, times
 * n2 along (dx2,dy2) every step2 (n1*n2 <= 2000 since 0.28, incl. the original). */
BS_API int32_t bs_sk_pattern_grid(bs_sketch* sk, const int64_t* ids, int32_t n, double dx1, double dy1,
                                  int32_t n1, double step1, double dx2, double dy2, int32_t n2, double step2,
                                  char** out_json);
/* Linked patterns (API 0.13): bs_sk_pattern_circular / _grid / _path copies
 * stay tied to the source: shape and size come from the source, so a
 * constraint or dimension on any instance changes all of them; the step
 * (grid vectors, circular angle unless over 360) is set by the first copies.
 * out_json gets "pattern": id. */
/* Copies along a chain of lines / arcs, or a circle (path ids, any order):
 * count instances incl. the source, spacing apart along the path (0 = spread
 * over the whole path), align != 0 turns copies with the path direction. The
 * path starts at its end nearest to the source. Each copy gets a point on the
 * path ("anchors"), it can slide along it. */
BS_API int32_t bs_sk_pattern_path(bs_sketch* sk, const int64_t* ids, int32_t n, const int64_t* path, int32_t npath,
                                  int32_t count, double spacing, int32_t align, char** out_json);
/* 0.28: one call for every kind with an editable definition and per-copy
 * functions. kind: 0 grid, 1 circular, 2 path. params_json:
 *   grid:     {"dir1":[x,y],"count1":n,"step1":mm,"dir2":[x,y],"count2":n,"step2":mm}
 *   circular: {"center":[x,y] | "center_point":id (point, circle or arc), "count":n,
 *              "start_angle":rad (0 = the original is the first instance),
 *              "end_angle":rad | "angle":sweep rad (2*pi = evenly over the circle),
 *              "direction":"ccw"|"cw"}
 *   path:     {"path":[ids],"count":n,"spacing":mm (0 = whole path),"align":bool,"reverse":bool}
 *   all:      "functions":{"scale","angle","x_offset","y_offset"} formulas (strings) of
 *             i, n and, by kind: circular angle, _%; grid row, col, w_%, h_%, _%;
 *             path length, curr_angle, length_%, _%. Bare numbers: scale factor,
 *             degrees, mm. Up to 2000 instances.
 * Copies whose scale is not 1 do not get copies of the source dimensions.
 * out_json: {"created","copies","pattern"(,"anchors")}. One undo step. */
BS_API int32_t bs_sk_pattern(bs_sketch* sk, const int64_t* ids, int32_t n, int32_t kind, const char* params_json,
                             char** out_json);
/* Rebuilds a pattern with changed parameters (a patch of the definition shown
 * in bs_sk_patterns_json "def"); copies are made anew (new ids). One undo step. */
BS_API int32_t bs_sk_pattern_update(bs_sketch* sk, int64_t pattern_id, const char* params_json, char** out_json);
/* [{"id","kind":"grid"|"circular"|"path","source":[ids],"copies":[[ids]...],
 *   "center"?: point id, "anchors"?: [point ids], "editable": bool, "def"?: definition (0.28)}] */
BS_API int32_t bs_sk_patterns_json(bs_sketch* sk, char** out_json);
/* Break the link: copies stay, keep their own shape constraints. One undo step. */
BS_API int32_t bs_sk_pattern_unlink(bs_sketch* sk, int64_t pattern_id);

/* --- Editing tools (0.16). (x, y) is the picked point on the curve, in sketch coordinates.
   out_json (may be NULL): {"created":[ids], "deleted":[ids]} etc., see docs/ffi-api.md. */
/* Trim: removes the span of a line/arc/circle between the nearest crossings around the pick.
   With no crossings the whole curve is deleted. Cut ends get COINCIDENT / POINT_ON_CURVE. */
BS_API int32_t bs_sk_trim(bs_sketch* sk, int64_t curve, double x, double y, char** out_json);
/* Extend: the end of a line/arc nearest the pick goes to the nearest crossing on its continuation. */
BS_API int32_t bs_sk_extend(bs_sketch* sk, int64_t curve, double x, double y, char** out_json);
/* Break: splits a curve at the crossings around the pick; pieces stay joined (COINCIDENT, COLLINEAR /
   same centre and radius). A circle needs two crossings. */
BS_API int32_t bs_sk_break(bs_sketch* sk, int64_t curve, double x, double y, char** out_json);
/* Corner of two lines: fillet arc of radius r (TANGENT, RADIUS dimension) ... */
BS_API int32_t bs_sk_fillet_corner(bs_sketch* sk, int64_t line_a, int64_t line_b, double r, char** out_json);
/* ... or chamfer line, d1 along line_a and d2 along line_b from the corner. */
BS_API int32_t bs_sk_chamfer_corner(bs_sketch* sk, int64_t line_a, int64_t line_b, double d1, double d2,
                                    char** out_json);
/* Offset of a connected chain of lines/arcs (or one circle) by dist to the side of (side_x, side_y).
   New lines are PARALLEL with one driving distance dimension (the others follow it), arcs CONCENTRIC. */
BS_API int32_t bs_sk_offset(bs_sketch* sk, const int64_t* ids, int32_t n, double dist, double side_x,
                            double side_y, char** out_json);
/* Move / rotate / scale a selection: scale about (cx, cy), rotate by angle (rad) about it, then move
   by (dx, dy). copy != 0 makes an independent copy instead of moving. */
BS_API int32_t bs_sk_transform(bs_sketch* sk, const int64_t* ids, int32_t n, double dx, double dy, double angle,
                               double cx, double cy, double scale, int32_t copy, char** out_json);
/* Whole path through an entity (for double-tap selection): curves joined end
 * to end (coincident constraint or same position), same construction flag.
 * A point selects its curve's chain. Read-only. */
BS_API int32_t bs_sk_chain(bs_sketch* sk, int64_t id, int64_t* out_ids, int32_t cap, int32_t* out_n);
/* Project model edges into the sketch as read-only reference geometry
 * (API 0.11): straight edges -> lines, circles/arcs parallel to the sketch ->
 * circles/arcs. They carry BS_SKE_EXTERNAL, can be used in any constraint and
 * snap, are not part of profiles, and can be deleted. Bodies are those before
 * this sketch. refs_json: ["edge:<body>/<name>", ...] (bs_scene_edge_ref or
 * bs_doc_sketch_refs_json "ref"). One sketch undo step. 0.29: refs_json may be
 * {"refs": [...], "passive": true} for dashed projections (BS_SKE_PASSIVE).
 * out_json (may be NULL): {"created":[ids],"skipped":[{"ref","reason"}]} */
BS_API int32_t bs_sk_project_edges(bs_sketch* sk, const char* refs_json, char** out_json);
/* Live projections (0.27): on every recompute a projected curve follows its
 * source edge (renamed edges are found again from where they were). If the
 * edge is gone, the projection is deleted when nothing refers to it, otherwise
 * it stays in place, fixed, with BS_SKE_BROKEN (no undo step for either;
 * BS_EV_DOC_CHANGED is posted and the model computes again).
 * bs_sk_unexternal: projections (curve ids or their points) become ordinary
 * geometry held by a FIX constraint; they take part in profiles. One undo step. */
BS_API int32_t bs_sk_unexternal(bs_sketch* sk, const int64_t* ids, int32_t n);
/* 0.29: dashed and solid projections. passive != 0: dashed (BS_SKE_PASSIVE), held for constraints
 * and snaps only; passive == 0: solid, bounds regions like an ordinary curve but still follows its
 * edge and cannot be edited. bs_sk_project_edges makes solid projections. Ids of curves or their
 * points; an id that is not a projection is BS_ERR_INVALID_ARG. One undo step (none if nothing changes).
 * A solid projection whose edge is gone stays (BS_SKE_BROKEN) even if nothing refers to it. */
BS_API int32_t bs_sk_set_projection_passive(bs_sketch* sk, const int64_t* ids, int32_t n, int32_t passive);
/* 0.29: [{"id", "source": "edge:...", "passive": bool, "broken": bool}] for every projected curve. */
BS_API int32_t bs_sk_projections_json(bs_sketch* sk, char** out_json);
/* Moves every constraint and dimension on `from` (and on its points) to `to`,
 * then deletes `from` (0.27). Line -> line, circle/arc -> circle/arc (points go
 * to the matching nearest point of `to`), point -> point, point -> curve
 * (COINCIDENT becomes POINT_ON_CURVE, others are tried as they are).
 * `from` may be a point of a curve (e.g. an end of a projection): then only
 * that point's constraints move and the curve stays; a broken projection with
 * nothing left on it is deleted.
 * Constraints that cannot move are deleted with `from` and listed.
 * One undo step. out_json (may be NULL): {"moved":[ids],"skipped":[{"constraint":id,"reason":"..."}]} */
BS_API int32_t bs_sk_replace_refs(bs_sketch* sk, int64_t from, int64_t to, char** out_json);
BS_API int32_t bs_sk_delete(bs_sketch* sk, const int64_t* ids, int32_t n);
BS_API int32_t bs_sk_set_construction(bs_sketch* sk, const int64_t* ids, int32_t n, int32_t on);

/* Constraint types. Refs per type are listed in docs/ffi-api.md. */
typedef enum bs_sk_constraint_type_e {
  BS_SKC_COINCIDENT = 1,
  BS_SKC_HORIZONTAL = 2,
  BS_SKC_VERTICAL = 3,
  BS_SKC_PARALLEL = 4,
  BS_SKC_PERPENDICULAR = 5,
  BS_SKC_TANGENT = 6,
  BS_SKC_EQUAL = 7,
  BS_SKC_CONCENTRIC = 8,
  BS_SKC_MIDPOINT = 9,
  BS_SKC_SYMMETRIC = 10,
  BS_SKC_COLLINEAR = 11,
  BS_SKC_POINT_ON_CURVE = 12,
  BS_SKC_FIX = 13,
  BS_SKC_SMOOTH = 14,         /* G2, reserved */
  BS_SKC_ELLIPSE_AXIS = 15,   /* 0.17, internal: refs {ellipse, construction line}; created with the ellipse */
  /* Dimensions (have a value/expression) */
  BS_SKC_DISTANCE = 100,      /* line length, point-point, point-line, parallel lines */
  BS_SKC_DISTANCE_X = 101,
  BS_SKC_DISTANCE_Y = 102,
  BS_SKC_RADIUS = 103,
  BS_SKC_DIAMETER = 104,
  BS_SKC_ANGLE = 105
} bs_sk_constraint_type_e;

/* Constraint flags */
#define BS_SKC_F_DRIVING 1u    /* dimension drives geometry (else reference) */
#define BS_SKC_F_CONFLICT 2u
#define BS_SKC_F_REDUNDANT 4u
#define BS_SKC_F_FORMULA 8u    /* expression is not a plain literal (show "fx") */
#define BS_SKC_F_AUTO 16u      /* created by snapping */
#define BS_SKC_F_PATTERN 32u   /* 0.19: copied onto a linked pattern copy; kept by the link (not solved) until unlinked */

/* 2026-12-26: takes any suitable selection in any order and may create several constraints as one
 * undo step (out_id = the first): horizontal / vertical / fix for many, equal / parallel /
 * collinear / concentric / coincident of all to the first, symmetric for two lines, circles or
 * arcs and an axis or a point, coincident of points and a curve = point on curve, concentric with
 * a point, perpendicular of a line and a circle = the line looks at its centre. */
BS_API int32_t bs_sk_add_constraint(bs_sketch* sk, int32_t type, const int64_t* refs,
                                    int32_t nrefs, int64_t* out_id);
/* expr NULL = current measured value. Creates a document parameter dN. */
BS_API int32_t bs_sk_add_dimension(bs_sketch* sk, int32_t type, const int64_t* refs,
                                   int32_t nrefs, const char* expr, int32_t driving,
                                   double label_x, double label_y, int64_t* out_id);
BS_API int32_t bs_sk_set_dimension_expr(bs_sketch* sk, int64_t constraint_id, const char* expr);
BS_API int32_t bs_sk_set_dimension_driving(bs_sketch* sk, int64_t constraint_id, int32_t driving);
/* Label position; one sketch undo step (0.24), none if the position is unchanged. */
BS_API int32_t bs_sk_set_dimension_label(bs_sketch* sk, int64_t constraint_id, double x, double y);
/* Deletes constraints and dimensions (one undo step). Since 0.20 a constraint of a linked
 * pattern's source also deletes its copies on the other instances (BS_SKC_F_PATTERN ones). */
BS_API int32_t bs_sk_delete_constraints(bs_sketch* sk, const int64_t* ids, int32_t n);
/* Which constraint types apply to this selection (for the context panel).
 * out_types capacity cap; *out_n = count. */
BS_API int32_t bs_sk_applicable_constraints(bs_sketch* sk, const int64_t* ids, int32_t n,
                                            int32_t* out_types, int32_t cap, int32_t* out_n);

/* --- Dragging (finger / stylus) --- */
/* Grab entities at (x,y). Points move to the finger; curves translate. */
BS_API int32_t bs_sk_drag_begin(bs_sketch* sk, const int64_t* ids, int32_t n, double x, double y);
/* Solves only the affected subsystem, warm-started. */
BS_API int32_t bs_sk_drag_move(bs_sketch* sk, double x, double y);
/* commit=1: keep result (one sketch undo step); 0: restore. */
BS_API int32_t bs_sk_drag_end(bs_sketch* sk, int32_t commit);

/* --- Snapping & picking --- */
typedef enum bs_snap_kind_e {
  BS_SNAP_NONE = 0,
  BS_SNAP_POINT = 1,       /* existing point / endpoint  -> coincident */
  BS_SNAP_MIDPOINT = 2,    /* -> midpoint */
  BS_SNAP_CENTER = 3,      /* circle/arc center -> coincident */
  BS_SNAP_ON_CURVE = 4,    /* -> point on curve */
  BS_SNAP_ORIGIN = 5,      /* -> coincident with origin */
  BS_SNAP_HORIZONTAL = 6,  /* aligned horizontally with ref point (from_xy or target) */
  BS_SNAP_VERTICAL = 7,
  BS_SNAP_TANGENT = 8,     /* line start tangent to curve */
  BS_SNAP_PERPENDICULAR = 9,
  BS_SNAP_PARALLEL = 10
} bs_snap_kind_e;

typedef struct bs_snap {
  int32_t kind;      /* bs_snap_kind_e */
  int32_t _pad;
  int64_t target;    /* entity snapped to (0 if none) */
  double x, y;       /* snapped position */
} bs_snap;

/* Best snap near (x,y) within radius (sketch units). from_xy: start point of
 * the element being drawn (NULL if none) — enables H/V/perp/parallel/tangent.
 * exclude: ids being drawn/dragged (ignored as targets). */
BS_API int32_t bs_sk_snap(bs_sketch* sk, double x, double y, double radius,
                          const double* from_xy, const int64_t* exclude, int32_t nexclude,
                          bs_snap* out_snap);
/* Turn a snap into the matching auto-constraint on point_id (or on the line
 * that ends at point_id for H/V/perp/parallel/tangent). out_constraint may be NULL. */
BS_API int32_t bs_sk_apply_snap(bs_sketch* sk, int64_t point_id, const bs_snap* snap,
                                int64_t* out_constraint);

#define BS_PICK_POINTS 1
#define BS_PICK_CURVES 2
#define BS_PICK_CONSTRAINTS 4
#define BS_PICK_ALL 7
/* Ids under (x,y) within radius, best first: point > curve > constraint label. */
BS_API int32_t bs_sk_pick(bs_sketch* sk, double x, double y, double radius, int32_t filter,
                          int64_t* out_ids, int32_t cap, int32_t* out_n);
/* Entities fully inside (window=1) or crossing (window=0) a rectangle. */
BS_API int32_t bs_sk_pick_rect(bs_sketch* sk, double x1, double y1, double x2, double y2,
                               int32_t window, int64_t* out_ids, int32_t cap, int32_t* out_n);

/* --- Snapshot for drawing (zero-copy) --- */
typedef struct bs_sk_entity {
  int64_t id;
  int32_t type;     /* bs_sk_entity_type_e */
  uint32_t flags;   /* BS_SKE_* */
  int64_t pts[3];   /* line: start,end; circle: center; arc: center,start,end */
  double g[6];      /* point: x,y | line: x1,y1,x2,y2 | circle: cx,cy,r | arc: cx,cy,r,a0,a1 */
} bs_sk_entity;

typedef struct bs_sk_constraint {
  int64_t id;
  int32_t type;     /* bs_sk_constraint_type_e */
  uint32_t flags;   /* BS_SKC_F_* */
  int64_t refs[4];
  int32_t nrefs;
  int32_t _pad;
  double value;     /* dimensions: current value (mm / rad); else 0 */
  double label_x, label_y;
  int64_t param_id; /* dimensions: document parameter (dN); else 0 */
} bs_sk_constraint;

typedef enum bs_sk_solve_status_e {
  BS_SOLVE_OK = 0,
  BS_SOLVE_UNDER = 1,     /* ok, dof > 0 */
  BS_SOLVE_CONFLICT = 2,  /* over-constrained: see BS_SKC_F_CONFLICT */
  BS_SOLVE_FAILED = 3     /* did not converge, last good geometry kept */
} bs_sk_solve_status_e;

typedef struct bs_sk_snapshot {
  uint64_t revision;
  int32_t solve_status;  /* bs_sk_solve_status_e */
  int32_t dof;           /* remaining degrees of freedom */
  int32_t n_entities;
  int32_t n_constraints;
  const bs_sk_entity* entities;
  const bs_sk_constraint* constraints;
  double solve_ms;       /* last solve time */
} bs_sk_snapshot;

/* Owned by the sketch. Valid until the next mutating call on sk or close. */
BS_API const bs_sk_snapshot* bs_sk_snapshot_get(bs_sketch* sk);
/* Dimension texts: [{"id","param_id","name":"d3","expr":"width/2",
 *   "value":20,"display":"20 mm","driving":true,"formula":true}] */
BS_API int32_t bs_sk_dimensions_json(bs_sketch* sk, char** out_json);
/* Closed regions available as profiles (schema in docs). */
BS_API int32_t bs_sk_profiles_json(bs_sketch* sk, char** out_json);
/* Profile containing (x,y) (smallest region). *out_profile = stable name. */
BS_API int32_t bs_sk_profile_at(bs_sketch* sk, double x, double y, char** out_profile);

/* Read-only sketch data WITHOUT an editing session (previews, export,
 * dimensions in model mode). The snapshot is an owned copy: free it with
 * bs_sk_snapshot_free. Works while another sketch is being edited. */
BS_API int32_t bs_doc_sketch_snapshot(bs_doc* doc, int64_t sketch_feature_id,
                                      bs_sk_snapshot** out_snapshot);
BS_API void bs_sk_snapshot_free(bs_sk_snapshot* snapshot);
BS_API int32_t bs_doc_sketch_dimensions_json(bs_doc* doc, int64_t sketch_feature_id,
                                             char** out_json);
BS_API int32_t bs_doc_sketch_plane(bs_doc* doc, int64_t sketch_feature_id, double out12[12]);
/* Same as bs_sk_curves_json without an editing session (API 0.18): committed state of the sketch. */
BS_API int32_t bs_doc_sketch_curves_json(bs_doc* doc, int64_t sketch_feature_id, char** out_json);

/* Vertices of the computed model (API 0.15), for picking and point refs:
 * [{"ref":"vertex:<body>/<name>","body":id,"p":[x,y,z]}]. body_id 0 = all bodies. */
BS_API int32_t bs_doc_body_vertices_json(bs_doc* doc, int64_t body_id, char** out_json);
/* Model reference geometry for a sketch (API 0.9): every edge of the bodies
 * that exist before this sketch, projected onto the sketch plane, and the
 * section where the plane cuts them, in sketch (x, y) coordinates:
 * {"computed_revision":N,
 *  "edges":[{"ref":"edge:<body>/<name>","body":id,"pts":[x,y,x,y,...]}...],
 *  "section":[{"body":id,"pts":[...]}...]}
 * Edges that project to a point are left out. Re-query after
 * BS_EV_SCENE_UPDATED. Works with or without an editing session. Runs the
 * kernel synchronously (tens of ms on typical parts). */
BS_API int32_t bs_doc_sketch_refs_json(bs_doc* doc, int64_t sketch_feature_id, char** out_json);

/* Same profile query without an editing session (for extrude selection). */
BS_API int32_t bs_doc_sketch_profiles_json(bs_doc* doc, int64_t sketch_feature_id,
                                           char** out_json);

/* ------------------------------------------------------------------ */
/* Scene: tessellated output for rendering (immutable, refcounted)     */
/* ------------------------------------------------------------------ */

typedef struct bs_scene bs_scene;

/* Latest published scene (never NULL for a valid doc; may be empty). */
BS_API bs_scene* bs_scene_acquire(bs_doc* doc);
BS_API void bs_scene_release(bs_scene* scene);
/* Scene as it was right BEFORE feature_id (bodies, datums and sketches of
 * the earlier features), e.g. to show the edges a fillet consumed while it is
 * being edited. Built from the last recompute, does not touch undo or the
 * rollback marker. Synchronous; usually instant, may mesh bodies that were
 * never displayed. Release with bs_scene_release. NULL on error
 * (bs_last_error_json: NOT_FOUND, STATE = not computed yet / rolled back). */
BS_API bs_scene* bs_scene_acquire_before(bs_doc* doc, int64_t feature_id);
BS_API uint64_t bs_scene_version(bs_scene* scene);

#define BS_BODY_VISIBLE 1u
#define BS_BODY_PREVIEW 2u      /* preview tool body: draw translucent */
#define BS_BODY_PREVIEW_CUT 4u  /* preview of a cut: draw red translucent */
#define BS_BODY_COARSE 8u       /* coarse tessellation, fine one is coming */
#define BS_BODY_ERROR 16u
#define BS_BODY_SUPPORT 32u     /* break-away print supports: draw translucent; cast no shadow, exported as usual */

typedef struct bs_body_mesh {
  int64_t body_id;
  uint32_t flags;          /* BS_BODY_* */
  uint32_t color_rgba;
  const float* positions;  /* xyz * n_vertices (world, mm) */
  const float* normals;    /* xyz * n_vertices */
  const uint32_t* indices; /* triangles, 3 * n_triangles */
  const int32_t* tri_face; /* face index per triangle */
  const float* edge_positions; /* line list: 2 vertices (xyz) per segment */
  const int32_t* seg_edge;     /* edge index per segment */
  int32_t n_vertices;
  int32_t n_triangles;
  int32_t n_faces;
  int32_t n_edge_segments;
  int32_t n_edges;
  int32_t _pad;
  double bbox[6];          /* min xyz, max xyz */
} bs_body_mesh;

BS_API int32_t bs_scene_body_count(bs_scene* scene);
BS_API int32_t bs_scene_body(bs_scene* scene, int32_t index, bs_body_mesh* out);
/* Painted colours (API 0.30): 0xRRGGBBAA per triangle, 0 = the body colour.
 * NULL if nothing on this body is painted. Triangles are already cut at the
 * painted heights. Owned by scene. */
BS_API const uint32_t* bs_scene_body_tri_colors(bs_scene* scene, int32_t body_index);
/* Stable reference strings for picking -> feature params. Owned by scene. */
BS_API const char* bs_scene_body_ref(bs_scene* scene, int32_t body_index);
BS_API const char* bs_scene_face_ref(bs_scene* scene, int32_t body_index, int32_t face_index);
BS_API const char* bs_scene_edge_ref(bs_scene* scene, int32_t body_index, int32_t edge_index);
/* Face info: {"type":"plane"|"cylinder"|..., "planar":true,"origin":[..],"normal":[..],"area":..} */
BS_API int32_t bs_scene_face_info_json(bs_scene* scene, int32_t body_index, int32_t face_index,
                                       char** out_json);

typedef enum bs_datum_type_e { BS_DATUM_PLANE = 1, BS_DATUM_AXIS = 2, BS_DATUM_POINT = 3 } bs_datum_type_e;
typedef struct bs_datum {
  int64_t feature_id;   /* 0 for origin datums */
  int32_t type;         /* bs_datum_type_e */
  uint32_t flags;       /* 1 = visible, 2 = origin */
  double origin[3];
  double dir1[3];       /* plane: x dir | axis: direction */
  double dir2[3];       /* plane: y dir */
  double size;          /* suggested display half-size, mm */
} bs_datum;
BS_API int32_t bs_scene_datum_count(bs_scene* scene);
BS_API int32_t bs_scene_datum(bs_scene* scene, int32_t index, bs_datum* out);
BS_API const char* bs_scene_datum_ref(bs_scene* scene, int32_t index);

/* Sketches shown in 3D: world-space line list per visible sketch. */
typedef struct bs_sketch_wire {
  int64_t feature_id;
  uint32_t flags;          /* 1 = visible, 2 = being edited */
  int32_t n_segments;
  const float* positions;  /* 2 vertices (xyz) per segment */
  const uint8_t* seg_kind; /* 0 normal, 1 construction */
} bs_sketch_wire;
BS_API int32_t bs_scene_sketch_count(bs_scene* scene);
BS_API int32_t bs_scene_sketch(bs_scene* scene, int32_t index, bs_sketch_wire* out);

/* ------------------------------------------------------------------ */
/* Drawing views (hidden-line projection, sections)                     */
/* ------------------------------------------------------------------ */

/* Orthographic view of bodies for drawing sheets. SYNCHRONOUS: 0.05 s to a
 * few seconds for complex parts, so call it from a background isolate.
 * Does not hold the document lock while computing. view_json and the
 * output JSON are described in docs/ffi-api.md, section 12. */
BS_API int32_t bs_view_project(bs_doc* doc, const char* view_json, char** out_json);

/* ------------------------------------------------------------------ */
/* Export & background jobs                                            */
/* ------------------------------------------------------------------ */

typedef enum bs_stl_quality_e {
  BS_STL_COARSE = 0, BS_STL_NORMAL = 1, BS_STL_FINE = 2, BS_STL_CUSTOM = 3
} bs_stl_quality_e;

typedef struct bs_stl_options {
  int32_t binary;            /* 1 binary (default), 0 ASCII */
  int32_t quality;           /* bs_stl_quality_e */
  double linear_deflection;  /* mm, CUSTOM only */
  double angular_deflection; /* rad, CUSTOM only */
  int32_t units;             /* 0 mm, 1 inch */
  int32_t per_body_files;    /* 1: path is a directory, one file per body */
} bs_stl_options;

/* body_ids NULL/n=0: all visible bodies. Runs in background: BS_EV_JOB_* */
BS_API int32_t bs_export_stl(bs_doc* doc, const char* path, const int64_t* body_ids, int32_t n,
                             const bs_stl_options* opts, int64_t* out_job_id);
/* Coloured 3MF (API 0.30): one object with a closed solid per colour (cut at
 * the painted heights) and painted triangles for painted faces; a filament
 * slot per colour, numbered from the bed up. Always millimetres; from opts
 * only the quality and deflections are used. body_ids NULL/n=0: all visible
 * bodies. Runs in background like bs_export_stl. */
BS_API int32_t bs_export_3mf(bs_doc* doc, const char* path, const int64_t* body_ids, int32_t n,
                             const bs_stl_options* opts, int64_t* out_job_id);
BS_API int32_t bs_job_cancel(int64_t job_id);

/* ------------------------------------------------------------------ */
/* Painting (API 0.30)                                                 */
/* ------------------------------------------------------------------ */
/* Ordered rules, later ones cover earlier ones:
 * [{"kind":"all"|"body"|"feature"|"face"|"height","color":"#RRGGBB"|null,
 *   "ref":"body:.."|"face:..", "feature":id, "from":"expr"|null, "to":"expr"|null}]
 * API 0.31, "height": "from_ref"/"to_ref" (body, face, edge, vertex or datum
 * reference; from/to are then offsets), "from_side"/"to_side" "bottom"|"top",
 * "distance":"expr" from "from" instead of "to".
 * color null = back to the material colour. Heights are world Z, expressions
 * may use parameters. Setting replaces the whole list (one undo step). */
BS_API int32_t bs_doc_paint_set_json(bs_doc* doc, const char* rules_json);
/* The rules plus "used" (paints something now), "from_value"/"to_value" (mm), "error". */
BS_API int32_t bs_doc_paint_json(bs_doc* doc, char** out_json);
/* API 0.31: distance in mm between two "body:", "face:", "edge:" or "vertex:"
 * references of the current model. Parallel flat faces and straight edges are
 * measured square to each other, everything else is the shortest distance. */
BS_API int32_t bs_doc_distance(bs_doc* doc, const char* ref_a, const char* ref_b, double* out_mm);

/* ------------------------------------------------------------------ */
/* GPU viewport rendering (offscreen OpenGL / OpenGL ES)               */
/* ------------------------------------------------------------------ */
/* Optional: the app falls back to its CPU renderer when
 * bs_gpu_available() returns 0 (no GL driver, GL < 2.0, self test failed,
 * or BLUESKETCH_NO_GPU set). All calls are thread-safe; GL work runs on
 * one internal thread that owns the context. */

/* 1 if the GPU renderer works (first call creates the context and runs a
 * self test, ~10-50 ms), 0 otherwise. */
BS_API int32_t bs_gpu_available(void);
/* GL_RENDERER / GL_VERSION or the reason it is unavailable (static). */
BS_API const char* bs_gpu_info(void);

/* Uploads a triangle mesh (indexed). Returns a handle > 0, 0 on error. */
BS_API int32_t bs_gpu_mesh_create(const float* positions, const float* normals, int32_t n_verts,
                                  const uint32_t* indices, int32_t n_tris);
BS_API void bs_gpu_mesh_destroy(int32_t mesh);
/* Per-triangle selection flags (n_tris bytes, non-zero = selected) or
 * NULL to clear. */
BS_API int32_t bs_gpu_mesh_set_selection(int32_t mesh, const uint8_t* tri_selected);
/* Per-triangle colours (API 0.30), 0xRRGGBBAA, 0 = color_rgba of the draw; NULL to clear. */
BS_API int32_t bs_gpu_mesh_set_colors(int32_t mesh, const uint32_t* tri_rgba);

typedef struct bs_gpu_draw {
  int32_t mesh;
  int32_t id_base;     /* id buffer value = id_base + triangle index */
  uint32_t color_rgba; /* 0xRRGGBBAA; AA < 255: translucent, over the opaque ones, body colour even with flat_fill */
} bs_gpu_draw;

typedef struct bs_gpu_view {
  /* world -> screen: sx = m[0]x+m[1]y+m[2]z+m[3], sy = m[4..7],
   * depth = m[8..11] (larger = nearer); sx, sy in logical px. */
  float m[12];
  float depth_min, depth_max; /* depth range to keep */
  float width, height;        /* logical viewport size, px */
  float view_dir[3];          /* towards the viewer, for lighting */
  float id_cell;              /* id buffer: one pixel per id_cell px */
  uint32_t fill_rgba;         /* drawing mode fill */
  uint32_t sel_rgba;          /* selected triangles */
  int32_t flat_fill;          /* 1: fill_rgba unlit instead of body colour */
} bs_gpu_view;

/* Renders the opaque bodies. color_out: color_w*color_h RGBA (top row
 * first, alpha 0 where empty), covering width x height. id_out:
 * id_w*id_h int32, pixel (x,y) samples screen point ((x+.5)*id_cell,
 * (y+.5)*id_cell): front triangle's id_base+index, -1 = empty
 * (ids up to 2^24-2).
 * Either output may be NULL. Returns BS_OK or an error code. */
BS_API int32_t bs_gpu_render(const bs_gpu_view* view, const bs_gpu_draw* draws, int32_t n_draws,
                             int32_t color_w, int32_t color_h, uint8_t* color_out,
                             int32_t id_w, int32_t id_h, int32_t* id_out);

/* Edge lines for the colour image: n segments (x y z x y z each). With
 * normals (n * 6: normals of the two triangles at the segment) the set is
 * silhouette candidates: a segment is drawn only where one triangle faces
 * the viewer and the other does not. Returns a handle > 0, 0 on error. */
BS_API int32_t bs_gpu_lines_create(const float* segments, const float* normals, int32_t n);
BS_API void bs_gpu_lines_destroy(int32_t lines);
/* Per-segment selection flags (n bytes) or NULL to clear. */
BS_API int32_t bs_gpu_lines_set_selection(int32_t lines, const uint8_t* selected);

typedef struct bs_gpu_line_draw {
  int32_t lines;
  uint32_t color_rgba;     /* visible segments */
  uint32_t sel_rgba;       /* selected segments */
  uint32_t hidden_rgba;    /* behind faces, dashed; alpha 0 = not drawn */
  float width, sel_width;  /* logical px */
  float hidden_width;      /* logical px */
  float dash, gap;         /* hidden dash pattern, logical px */
} bs_gpu_line_draw;

/* bs_gpu_render plus lines drawn over the faces in color_out (depth
 * tested; depth_bias, in depth units towards the viewer, keeps lines on
 * their own faces visible). Lines are not written to id_out. */
BS_API int32_t bs_gpu_render2(const bs_gpu_view* view, const bs_gpu_draw* draws, int32_t n_draws,
                              const bs_gpu_line_draw* lines, int32_t n_lines, float depth_bias,
                              int32_t color_w, int32_t color_h, uint8_t* color_out,
                              int32_t id_w, int32_t id_h, int32_t* id_out);

/* ------------------------------------------------------------------ */
/* Light and shadow (API 0.32)                                         */
/* ------------------------------------------------------------------ */
/* A light source is a timeline feature of type "light" (params: docs/ffi-api.md,
 * section 12.2). It is not geometry: no body, not exported, no booleans. */

/* Resolved lights of a scene: [{"id","kind","on","position","direction",...}]. */
BS_API int32_t bs_scene_lights_json(bs_scene* scene, char** out_json);

typedef struct bs_shadow bs_shadow;
typedef struct bs_shadow_info {
  double plane[12];         /* origin, x, y, normal of the screen */
  double rect[4];           /* u0 v0 u1 v1 on the screen, mm */
  int32_t w, h;             /* row 0 is at v0 */
  const float* lux;         /* w*h, illuminance with the model; NULL if pixels = 0 */
  const float* open_lux;    /* w*h, the same without the model: shadow = 1 - lux/open_lux */
  const char* outline_json; /* NULL if outline_pixels = 0 */
} bs_shadow_info;
/* Shadow of the model on a plane. SYNCHRONOUS (milliseconds to about a
 * second), any thread. Request, all fields optional:
 * {"lights":[feature ids], "screen":{"origin","x","y"}, "rect":[u0,v0,u1,v1],
 *  "pixels":1024, "samples":128, "bodies":[ids], "outline_pixels":0}
 * outline_json: [{"light","tolerance","regions":[{"outer","holes"}]}], the
 * shadow as if the light were a point at its centre, in screen mm. */
BS_API int32_t bs_shadow_compute(bs_scene* scene, const char* request_json, bs_shadow** out);
/* Pointers live until bs_shadow_free. */
BS_API int32_t bs_shadow_get(bs_shadow* shadow, bs_shadow_info* out);
BS_API void bs_shadow_free(bs_shadow* shadow);

/* The 3D view lit by the scene's lights, with shadows. Runs on the CPU in a
 * thread of its own; the tracer keeps the scene alive. */
typedef struct bs_light_tracer bs_light_tracer;
typedef void (*bs_light_done_cb)(void* user, int64_t token, int32_t status);
BS_API bs_light_tracer* bs_light_tracer_new(bs_scene* scene);
/* Cancels, waits and calls the callbacks still due before returning. */
BS_API void bs_light_tracer_free(bs_light_tracer* tracer);
/* {"selected":[refs], "exposure":1, "ambient":0.1, "screens":true}; used from the next start. */
BS_API int32_t bs_light_tracer_options(bs_light_tracer* tracer, const char* options_json);
/* Draws the view into rgba (w*h*4, premultiplied, top row first), which must
 * stay valid until the callback for this token. quality 0: while moving, 1:
 * final. A newer start cancels the running one (status BS_ERR_CANCELLED).
 * view: m, width and height are used. The callback comes from any thread. */
BS_API int32_t bs_light_tracer_start(bs_light_tracer* tracer, const bs_gpu_view* view, int32_t w, int32_t h,
                                     int32_t quality, uint8_t* rgba, bs_light_done_cb done, void* user,
                                     int64_t token);

/* ------------------------------------------------------------------ *
 * Pictures -> sketch contours (0.35). docs/ffi-api.md, section on pictures.
 * A picture is opened once (pixels or SVG text), traced as often as
 * needed for a preview (any thread) and then put into a sketch.
 * ------------------------------------------------------------------ */
typedef struct bs_image bs_image;

/* rgba: w * h * 4 bytes, top row first, straight alpha. NULL on error. */
BS_API bs_image* bs_image_open_rgba(const uint8_t* rgba, int32_t w, int32_t h);
BS_API bs_image* bs_image_open_svg(const char* text, int64_t len);
BS_API void bs_image_close(bs_image* img);
BS_API int32_t bs_image_info_json(bs_image* img, char** out);
BS_API int32_t bs_image_trace_json(bs_image* img, const char* options_json, char** out);

/* Contours of img go into the sketch as lines and arcs, one undo step.
 * replace: 0, or the id of a picture whose contours they take the place
 * of. out: {"picture", "edges", "pieces"}. */
BS_API int32_t bs_sk_picture_set(bs_sketch* sk, bs_image* img, const char* options_json, int64_t replace, char** out);
BS_API int32_t bs_sk_pictures_json(bs_sketch* sk, char** out);
/* The contours become ordinary lines and arcs (up to 200). */
BS_API int32_t bs_sk_picture_unlink(bs_sketch* sk, int64_t picture);

/* Pictures lying on planes as references: features of type "image". [{"id",
 * "name","source","plane","o","x","y","width","height","opacity"}]: centre
 * and axes in the model, mm. params_json: NULL, or the parameters of a
 * picture being placed (feature = 0) or edited, given in place of the
 * stored ones. "source" is the entry (bs_doc_get_entry) with its file. */
BS_API int32_t bs_doc_images_json(bs_doc* doc, const char* params_json, int64_t feature, char** out);

#ifdef __cplusplus
}
#endif
#endif /* BLUESKETCH_H */
