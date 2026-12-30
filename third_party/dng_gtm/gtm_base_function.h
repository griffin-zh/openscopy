/*****************************************************************************/
// Base functions (shapes) for dng_gtm.
//
// Pure base shapes that the brightness modulation layer composes — no slider
// or scene-stat dependency lives here. Given parameters (or control points),
// these evaluate the curve.
//
//   acr3_evaluate              4-segment Bezier tone curve, fitted to ACR3.
//   betadev_soft               BetaDev with tanh soft saturation  (Whites family)
//   betadev_hard               BetaDev with hard clamp + xs floor (Blacks family)
//   zone_blend_evaluate        4-zone partition-of-unity cubic Bezier
//                              (Contrast curve, given theta[14] control pts)
//   zone_weight_hat            Wendland C2 bump weight for a single zone
/*****************************************************************************/

#ifndef __gtm_base_function__
#define __gtm_base_function__

#include "gtm_math.h"

namespace dng_gtm {

/*****************************************************************************/

// ACR3 base tone curve.
// 4-segment parametric cubic Bezier with C1 continuity, fitted to the
// original 1025-point LUT: RMS=5.3 LSB, Max=49.7 LSB (16-bit).

real64 acr3_evaluate (real64 x);

real64 acr3_evaluate_inverse (real64 y);

/*****************************************************************************/

// BetaDev soft-saturated shape (Whites family).
//
//   dev      = A * x^alpha * (1-x)^beta
//   headroom = (1-x) if dev>0 else x
//   y        = x + headroom * tanh(dev / headroom)
//
// Endpoint-preserving (y=x at x=0 and x=1) and free of hard kinks.

real64 betadev_soft (real64 x, real64 A, real64 alpha, real64 beta);

/*****************************************************************************/

// BetaDev hard-clamped shape (Blacks family).
//
//   xs  = max(x, 1e-12)             // floor to avoid pow(0, negative)
//   dev = A * xs^alpha * (1-xs)^beta
//   y   = clamp(x + dev, 0, 1)

real64 betadev_hard (real64 x, real64 A, real64 alpha, real64 beta);

/*****************************************************************************/

// Zone-blend cubic Bezier evaluator (Contrast curve).
//
// 4 overlapping zones with partition-of-unity Wendland C2 weights.
// theta[14] are zone-major control-point y-values:
//   blacks    : [0,        theta[0], theta[1], theta[2]]   (P0=0 anchor)
//   shadow    : [theta[3], theta[4], theta[5], theta[6]]
//   highlight : [theta[7], theta[8], theta[9], theta[10]]
//   whites    : [theta[11],theta[12],theta[13], 1.0]       (P3=1 anchor)
//
// theta is expected to be monotonicity-clamped by the caller.

real64 zone_blend_evaluate (real64 x, const real64 theta [14]);

/*****************************************************************************/

// Wendland C2 bump weight (unnormalized) for zone z at x.
// Used by GUI overlays to display the partition-of-unity weights.

real64 zone_weight_hat (int32 zone, real64 x);

/*****************************************************************************/

} // namespace dng_gtm

#endif // __gtm_base_function__
