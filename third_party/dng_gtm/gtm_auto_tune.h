/*****************************************************************************/
// Auto-tune: given scene stats + histogram (+ optional EXIF for LV), pick
// (exposure, contrast, whites, blacks) slider values that drive the
// post-curve image toward a target percentile layout.
//
// Algorithm (5 phases):
//   1. Estimate LV from EXIF (fallback: bias = 0).
//   2. Closed-form exposure: log2(target_mid / scene_mean), clamped [-2,+2].
//   3. Percentile + content-stat pre-scaling by exposure factor.
//   4. Backlight detection -> percentile weight adjustment.
//   5. Two-stage grid search (coarse +/-50 step 10, then fine +/-10 step 2)
//      minimizing weighted (output_percentile - target)^2 + small (c,w,b)
//      regularization.
//
// This was originally `ComputeAutoTone` in dng-gui/controller/AutoTone.cpp.
// Math is preserved bit-for-bit; the only changes are (a) input/output
// types live in dng_gtm, (b) the ACR3 lookup goes through the lib's own
// dng_gtm::acr3_evaluate so the file has no dng_sdk dependency.
/*****************************************************************************/

#ifndef __gtm_auto_tune__
#define __gtm_auto_tune__

#include "gtm_math.h"
#include "gtm_brightness.h"     // scene_stats

namespace dng_gtm {

/*****************************************************************************/

struct auto_tune_input
	{

	// Scene stats (same form as scene_stats for curve construction).
	// stdev is unused by auto-tune; can be left at default.
	scene_stats stats;

	// Histogram bins for percentile extraction + backlight detection.
	// Pass histogram_data() / size(). histogram_count == 0 disables
	// auto-tune (result will be all zeros).
	const float *histogram        = nullptr;
	int32        histogram_count  = 0;

	// EXIF for light-value (LV) estimation. Leave at 0 to skip (bias = 0).
	real64 exposure_time_sec = 0.0;
	real64 f_number          = 0.0;
	real64 iso               = 0.0;

	};

/*****************************************************************************/

struct auto_tune_result
	{
	real64 exposure = 0.0;        // EV stops
	real64 contrast = 0.0;        // slider [-100, +100]
	real64 whites   = 0.0;        // slider [-100, +100]
	real64 blacks   = 0.0;        // slider [-100, +100]
	};

/*****************************************************************************/

auto_tune_result auto_tune (const auto_tune_input &input);

/*****************************************************************************/

} // namespace dng_gtm

#endif // __gtm_auto_tune__
