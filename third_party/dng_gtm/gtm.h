/*****************************************************************************/
// dng_gtm — Global Tone Mapping leaf library.
//
// Self-contained (no dng_sdk dependency) Contrast2012 / Whites2012 /
// Blacks2012 tone algorithms + ACR3 base curve.
//
// Internal organization:
//   gtm_base_function : pure base shapes (ACR3 curve, BetaDev soft/hard,
//                       zone-blend Bezier evaluator, Wendland weight)
//   gtm_brightness    : slider+stats -> control-points / parameters,
//                       plus the `curve` class that orchestrates the pipeline
//   gtm_data          : fitted coefficient tables (Blacks BetaDev)
//   gtm_math          : self-contained real64 / clamp helpers
//
// Public API for hosts (e.g. dng_render): see gtm_brightness.h
//   - struct dng_gtm::scene_stats
//   - class  dng_gtm::curve     (curve factory: ctor -> Evaluate)
//   - constants dng_gtm::kBlacksShadowThreshold (host uses for shadow_10 stat)
/*****************************************************************************/

#ifndef __gtm__
#define __gtm__

#include "gtm_math.h"
#include "gtm_data.h"
#include "gtm_base_function.h"
#include "gtm_brightness.h"
#include "gtm_auto_tune.h"

#endif // __gtm__
