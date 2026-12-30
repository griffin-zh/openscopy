#pragma once

#include <cstdint>

#if defined(_WIN32)
#if defined(OPENSCOPY_C_API_EXPORTS)
#define OS_API __declspec(dllexport)
#elif defined(OPENSCOPY_C_API_SHARED)
#define OS_API __declspec(dllimport)
#else
#define OS_API
#endif
#else
#define OS_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef enum os_status_t {
  OS_OK = 0,
  OS_ERR_INVALID_ARG = 1,
  OS_ERR_IO = 2,
  OS_ERR_INVALID_FLAT_REF = 3,
  OS_ERR_PROCESSING = 4,
  OS_ERR_MODEL_PACKAGE = 5,
  OS_ERR_LICENSE_BLOCKED = 6,
  OS_ERR_NOT_SUPPORTED = 7,
  OS_ERR_BUFFER_TOO_SMALL = 8,
  OS_ERR_CANCELLED = 9
} os_status_t;

typedef struct os_stack_options_t {
  int32_t max_frames;
  int32_t align_frames;
  int32_t fusion_mode;          // 0 = PMax, 1 = DMap
  int32_t enable_micro_motion;  // 0 = off, 1 = on (DIS optical flow)
  int32_t auto_crop_valid_roi;  // 0 = off, 1 = on
  double max_alignment_residual;
  double um_per_pixel;
  const char* objective_label;
  const char* illumination_label;
} os_stack_options_t;

typedef struct os_stack_report_t {
  int32_t total_frames_read;
  int32_t keyframes_selected;
  int32_t blur_frames_dropped;
  int32_t fallback_triggered;
  double motion_locked_ratio;
  double sharpness_best_single;
  double sharpness_stacked;
  double sharpness_gain;
  double elapsed_ms;
} os_stack_report_t;

typedef struct os_enhance_options_t {
  int32_t blind_flat_field;
  int32_t auto_crop_eyepiece;
  int32_t auto_white_balance;
  int32_t stabilize;
  int32_t timelapse_stride;
  int32_t isp_preset;        // 0=legacy MicroIsp, 1=brightfield, 2=pseudo_phase, 3=darkfield, 4=rheinberg, 5=gfp
  int32_t enable_global_3a;  // 1=two-pass video Global 3A lock (when isp_preset > 0)
  double um_per_pixel;
  const char* flat_ref_path;
  const char* objective_label;
  const char* illumination_label;
} os_enhance_options_t;

typedef struct os_enhance_report_t {
  int32_t frames_processed;
  int32_t frames_written;
  int32_t eyepiece_crop_applied;
  double p50_frame_ms;
  double p95_frame_ms;
  double effective_fps;
} os_enhance_report_t;

OS_API os_status_t os_stack_video(const char* input_video_path,
                                  const char* output_image_path,
                                  const os_stack_options_t* options,
                                  os_stack_report_t* out_report);

OS_API os_status_t os_stack_video_ex(const char* input_video_path,
                                     const char* output_image_path,
                                     const char* output_best_single_path,
                                     const char* output_depth_path,
                                     const os_stack_options_t* options,
                                     os_stack_report_t* out_report);

OS_API os_status_t os_enhance_video(const char* input_video_path,
                                    const char* output_video_path,
                                    const os_enhance_options_t* options,
                                    os_enhance_report_t* out_report);

typedef struct os_timelapse_options_t {
  int32_t sampling_mode;        // 0 = stride, 1 = window_avg, 2 = adaptive
  double target_duration_sec;
  double output_fps;
  double capture_interval_sec;  // <= 0 for video files; > 0 for image sequence folders
  int32_t window_avg_frames;
  int32_t enable_deflicker;
  int32_t enable_color_smooth;
  int32_t enable_drift_lock;    // Legacy switch; 0 forces stab_mode=0
  int32_t stab_mode;            // 0 = off, 1 = lock (fixed stage), 2 = smooth_path (4-DOF)
  double zoom_start;            // <= 0 defaults to 1.0
  double zoom_end;              // <= 0 defaults to 1.0
  double zoom_anchor_x;         // Normalized [0, 1], <= 0 or > 1 defaults to 0.5
  double zoom_anchor_y;         // Normalized [0, 1], <= 0 or > 1 defaults to 0.5
  int32_t show_timecode_hud;
  double um_per_pixel;
  const char* objective_label;
  const char* illumination_label;
} os_timelapse_options_t;

typedef struct os_timelapse_report_t {
  int32_t input_frames;
  int32_t output_frames;
  double physical_duration_sec;
  double effective_speedup;
  double flicker_before;
  double flicker_after;
  double color_jitter_before;
  double color_jitter_after;
  double max_drift_px;
  double traj_jitter_before;
  double traj_jitter_after;
  double elapsed_ms;
} os_timelapse_report_t;

OS_API os_status_t os_build_timelapse(const char* input_path,
                                      const char* output_video_path,
                                      const os_timelapse_options_t* options,
                                      os_timelapse_report_t* out_report);

OS_API int32_t os_scale_bar_pixels(double um_per_pixel,
                                   double zoom_factor,
                                   int32_t image_width,
                                   double* out_bar_um);

typedef struct os_recognizer_t os_recognizer_t;

typedef struct os_specimen_t {
  float x1;
  float y1;
  float x2;
  float y2;
  float conf;
  float margin;
  float size_um;
  float speed_px_s;
  int32_t track_id;
  int32_t class_id;
} os_specimen_t;

typedef struct os_recognize_options_t {
  int32_t device_pref;      // 0 = auto, 1 = gpu, 2 = cpu
  int32_t frame_stride;     // <= 0 defaults to 1
  int32_t max_frames;       // <= 0 means all
  float conf_override;      // < 0 uses manifest default
  double um_per_pixel;      // <= 0 uncalibrated
  int32_t enforce_commercial_gate;
} os_recognize_options_t;

typedef struct os_recognize_report_t {
  int32_t frames_processed;
  int32_t unique_tracks;
  double avg_infer_ms;
  double elapsed_ms;
} os_recognize_report_t;

// device_pref: 0=auto, 1=gpu, 2=cpu
OS_API os_status_t os_recognizer_create(const char* model_dir,
                                        int32_t device_pref,
                                        os_recognizer_t** out_handle);

OS_API const char* os_recognizer_active_provider(const os_recognizer_t* handle);
OS_API const char* os_recognizer_fallback_reason(const os_recognizer_t* handle);
OS_API const char* os_recognizer_class_name(const os_recognizer_t* handle, int32_t class_id, int32_t zh);

OS_API os_status_t os_recognizer_run_bgr(os_recognizer_t* handle,
                                         const uint8_t* bgr_data,
                                         int32_t width,
                                         int32_t height,
                                         int32_t stride_bytes,
                                         int32_t use_tracker,
                                         double timestamp_ms,
                                         double um_per_pixel,
                                         os_specimen_t* out_items,
                                         int32_t capacity,
                                         int32_t* out_count);

OS_API void os_recognizer_destroy(os_recognizer_t* handle);

OS_API os_status_t os_recognize_video(const char* input_video_path,
                                      const char* output_dir,
                                      const char* model_dir,
                                      const os_recognize_options_t* options,
                                      os_recognize_report_t* out_report);

typedef struct os_advise_options_t {
  const char* model_dir;
  const char* preview_dir;
  double um_per_pixel;
  int32_t device_pref;  // 0 = auto, 1 = gpu, 2 = cpu
} os_advise_options_t;

// Analyzes a video, image, or image sequence directory and writes a UTF-8 JSON triage report.
OS_API os_status_t os_analyze_media(const char* input_path,
                                    const os_advise_options_t* options,
                                    char* out_json_utf8,
                                    int32_t json_buf_cap,
                                    int32_t* out_written_len);

// Extracts a single frame at normalized_pos in [0.0, 1.0] from a video to a PNG file for UI review.
OS_API os_status_t os_extract_video_frame_png(const char* video_path,
                                              double normalized_pos,
                                              const char* out_png_path,
                                              int32_t* out_width,
                                              int32_t* out_height,
                                              double* out_duration_sec);

// Builds a cached playable preview MP4 and evenly sampled thumbnail PNGs for an image sequence dir.
OS_API os_status_t os_prepare_sequence_preview(const char* seq_dir_utf8,
                                               const char* out_dir_utf8,
                                               double preview_fps,
                                               int32_t max_thumbs,
                                               int32_t thumb_max_dim,
                                               char* out_json_utf8,
                                               int32_t json_buf_cap,
                                               int32_t* out_written_len);

typedef void (*os_pipeline_progress_cb_t)(int32_t step_index,
                                          int32_t total_steps,
                                          double progress_01,
                                          const char* step_name_utf8,
                                          void* user_data);

typedef struct os_isp_params_t {
  int32_t use_custom_params;      // 0 = preset defaults, 1 = apply fine-grained Camera-Raw fields
  int32_t preset;                 // 1 = brightfield, 2 = pseudo_phase, 3 = darkfield, 4 = rheinberg, 5 = gfp
  int32_t enable_dpc;
  float lsc_strength;             // [0.0, 1.0]
  float cac_fringe_strength;      // [0.0, 1.0]
  int32_t enable_ae;
  int32_t enable_awb;
  int32_t global_3a_lock;
  float exposure_ev;              // [-2.0, +2.0] EV stops
  float wb_temperature;           // [-1.0, +1.0] (-100 cool, +100 warm)
  float wb_tint;                  // [-1.0, +1.0] (-100 green, +100 magenta)
  float contrast;                 // [-100.0, +100.0] dng_gtm Contrast2012
  float highlights;               // [-100.0, +100.0] dng_local_tone Highlights2012
  float shadows;                  // [-100.0, +100.0] dng_local_tone Shadows2012
  float whites;                   // [-100.0, +100.0] dng_gtm Whites2012
  float blacks;                   // [-100.0, +100.0] dng_gtm Blacks2012
  float clarity;                  // [-100.0, +100.0] Guided-Filter mid-frequency clarity
  int32_t enable_pseudo_phase;
  float luma_denoise_strength;    // [0.0, 1.0]
  float chroma_denoise_strength;  // [0.0, 1.0]
  float vibrance;                 // [-100.0, +100.0] saturation-adaptive color boost
  float saturation;               // [-100.0, +100.0] (-100 = monochrome, 0 = neutral, +100 = 2x)
  int32_t enable_darkfield_black_floor;
  float darkfield_black_floor;    // [0.0, 0.20]
} os_isp_params_t;

typedef struct os_pipeline_options_t {
  double trim_start_sec;
  double trim_end_sec;
  int32_t auto_crop_eyepiece;
  int32_t recon_mode;           // 0 = none, 1 = stabilize, 2 = focus_stack, 3 = timelapse
  int32_t stack_max_frames;
  int32_t stack_fusion_mode;    // 0 = PMax, 1 = DMap
  int32_t timelapse_sampling;   // 0 = stride, 1 = window_avg, 2 = adaptive
  int32_t timelapse_stab_mode;  // 0 = off, 1 = lock, 2 = smooth
  double timelapse_target_sec;
  int32_t enable_visual_isp;
  int32_t isp_preset;           // 1 = brightfield, 2 = pseudo_phase, 3 = darkfield, 4 = rheinberg, 5 = gfp
  int32_t enable_global_3a;
  int32_t enable_ai_recognize;
  int32_t recognize_stride;
  int32_t device_pref;          // 0 = auto, 1 = gpu, 2 = cpu
  int32_t burn_annotations;
  double um_per_pixel;
  const char* model_dir;
  const char* objective_label;
  const char* illumination_label;
  os_isp_params_t isp_params;
  int32_t use_manual_crop;
  double manual_crop_x_norm;
  double manual_crop_y_norm;
  double manual_crop_w_norm;
  double manual_crop_h_norm;
} os_pipeline_options_t;

// Executes the dual-branch geometry-aligned pipeline:
// Stage 1 Eyepiece Crop -> Stage 2 Spatio-Temporal Recon -> Branch 3A Visual ISP || Branch 3B Natural-Color V5 AI.
OS_API os_status_t os_run_pipeline(const char* input_path,
                                   const char* output_dir,
                                   const os_pipeline_options_t* options,
                                   os_pipeline_progress_cb_t progress_cb,
                                   void* user_data,
                                   char* out_json_utf8,
                                   int32_t json_buf_cap,
                                   int32_t* out_written_len);

// Allocates a monotonic job ID before invoking os_run_pipeline so cancellation is race-free.
OS_API int64_t os_pipeline_begin_job(void);

// Requests cooperative cancellation of job_id (or the active job if job_id <= 0).
OS_API void os_pipeline_cancel_job(int64_t job_id);

// Renders an instant (<50ms) geometry-aligned before/after single-frame ISP preview.
OS_API os_status_t os_preview_frame_isp(const char* input_path,
                                        double normalized_pos,
                                        int32_t auto_crop_eyepiece,
                                        int32_t isp_preset,
                                        double um_per_pixel,
                                        const char* out_before_png,
                                        const char* out_after_png);

// Extended instant (<50ms) single-frame preview accepting fine-grained Camera-Raw Micro-ISP parameters.
OS_API os_status_t os_preview_frame_isp_ex(const char* input_path,
                                           double normalized_pos,
                                           int32_t auto_crop_eyepiece,
                                           int32_t enable_visual_isp,
                                           const os_isp_params_t* isp_params,
                                           double um_per_pixel,
                                           const char* out_before_png,
                                           const char* out_after_png);

typedef struct os_live_video_session_t os_live_video_session_t;

typedef struct os_live_roi_t {
  float x1_norm;     // Normalized [0.0, 1.0] in full media frame coordinates
  float y1_norm;
  float x2_norm;
  float y2_norm;
  float conf;
  float size_um;     // > 0 only when um_per_pixel > 0, else 0
  float speed_px_s;
  int32_t track_id;
  int32_t class_id;
  int32_t coasting;  // 0 = matched this tick, 1..2 = held across brief missed detection
} os_live_roi_t;

#define OS_LIVE_TRAIL_MAX 16

typedef struct os_live_roi_v2_t {
  float x1_norm;
  float y1_norm;
  float x2_norm;
  float y2_norm;
  float conf;
  float major_px;
  float minor_px;
  float angle_deg;        // [-90, +90] image-space major axis angle
  float area_px2;
  float circularity;      // (0, 1]
  float major_um;         // > 0 only when um_per_pixel > 0
  float minor_um;         // > 0 only when um_per_pixel > 0
  float area_um2;         // > 0 only when um_per_pixel > 0
  float speed_px_s;
  float mean_speed_px_s;
  float path_len_px;
  float net_disp_px;
  float linearity;        // [0, 1] net displacement / cumulative path length
  float speed_um_s;
  float mean_speed_um_s;
  float path_len_um;
  float net_disp_um;
  int32_t track_id;
  int32_t class_id;
  int32_t coasting;
  int32_t trail_count;    // [0, OS_LIVE_TRAIL_MAX]
  float trail_x_norm[OS_LIVE_TRAIL_MAX];
  float trail_y_norm[OS_LIVE_TRAIL_MAX];
} os_live_roi_v2_t;

typedef struct os_live_step_info_t {
  int32_t video_width;
  int32_t video_height;
  double video_fps;
  double video_duration_sec;
  double frame_ts_ms;
  double infer_ms;
  int32_t eyepiece_cropped;
} os_live_step_info_t;

// Creates a warm-cached live recognition session for non-blocking playback ROI overlay.
OS_API os_status_t os_live_video_session_create(const char* model_dir,
                                                int32_t device_pref,
                                                os_live_video_session_t** out_session);

// Binds a video, single image, or image-sequence folder without blocking UI playback.
// auto_crop_eyepiece: 0 = full frame, non-zero = auto-detect circular eyepiece ROI and project boxes back.
OS_API os_status_t os_live_video_session_open(os_live_video_session_t* session,
                                              const char* media_path,
                                              int32_t auto_crop_eyepiece);

// Steps live recognition at playback_ts_ms with temporal box smoothing & anti-blink coasting.
OS_API os_status_t os_live_video_session_step(os_live_video_session_t* session,
                                              double playback_ts_ms,
                                              double um_per_pixel,
                                              os_live_roi_t* out_rois,
                                              int32_t capacity,
                                              int32_t* out_count,
                                              os_live_step_info_t* out_info);

OS_API const char* os_live_video_session_provider(const os_live_video_session_t* session);
OS_API const char* os_live_video_session_class_name(const os_live_video_session_t* session,
                                                    int32_t class_id,
                                                    int32_t zh);

OS_API void os_live_video_session_destroy(os_live_video_session_t* session);

// Extended live recognition step returning rotation-invariant Feret morphometry, kinematics, and trails.
OS_API os_status_t os_live_video_session_step_v2(os_live_video_session_t* session,
                                                 double playback_ts_ms,
                                                 double um_per_pixel,
                                                 os_live_roi_v2_t* out_rois,
                                                 int32_t capacity,
                                                 int32_t* out_count,
                                                 os_live_step_info_t* out_info);

// Snaps a normalized cursor point to the strongest local optical edge on the active decoded frame,
// optionally sampling a square RGBA pixel patch (patch_side x patch_side x 4 bytes) for a 4x loupe.
OS_API os_status_t os_live_video_session_snap_point(os_live_video_session_t* session,
                                                    double x_norm,
                                                    double y_norm,
                                                    int32_t radius_px,
                                                    int32_t use_eyepiece_crop_space,
                                                    double* out_x_norm,
                                                    double* out_y_norm,
                                                    double* out_strength,
                                                    int32_t* out_snapped,
                                                    uint8_t* out_rgba_patch,
                                                    int32_t patch_side);

// Snaps a normalized cursor point on a static image file (cached across drag ticks) and samples an RGBA patch.
OS_API os_status_t os_snap_image_edge_point(const char* image_path_utf8,
                                            double x_norm,
                                            double y_norm,
                                            int32_t radius_px,
                                            double* out_x_norm,
                                            double* out_y_norm,
                                            double* out_strength,
                                            int32_t* out_snapped,
                                            uint8_t* out_rgba_patch,
                                            int32_t patch_side);

// Exports an 8-bit or 16-bit lossless Baseline TIFF embedding ImageJ spatial micron calibration tags.
OS_API os_status_t os_export_calibrated_tiff(const char* input_image_path_utf8,
                                             const char* output_tiff_path_utf8,
                                             double um_per_pixel,
                                             const char* objective_label_ascii,
                                             const char* illumination_label_ascii,
                                             int32_t burn_scale_bar);

// Exports a share-ready side-by-side comparison PNG (still) or H.264 MP4 (video).
// When extra_um_per_pixel > 0, overlays an honest scale bar on the right panel before compositing.
OS_API os_status_t os_export_side_by_side(const char* left_before_path,
                                          const char* right_after_path,
                                          const char* output_path,
                                          const char* left_label_ascii,
                                          const char* right_label_ascii,
                                          int32_t auto_crop_left_eyepiece,
                                          double extra_um_per_pixel,
                                          const char* objective_label_ascii,
                                          const char* illumination_label_ascii);

#ifdef __cplusplus
}
#endif
