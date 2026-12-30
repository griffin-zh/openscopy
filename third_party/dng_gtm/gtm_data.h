/*****************************************************************************/
// Coefficient tables for dng_gtm (Blacks2012 BetaDev model).
/*****************************************************************************/

#ifndef __gtm_data__
#define __gtm_data__

#include "gtm_math.h"

namespace dng_gtm {

/*****************************************************************************/

// Blacks2012 BetaDev coefficients.
//
// Model: y = clamp(x + A*x^alpha*(1-x)^beta, 0, 1)
//   A(v,s)     = (c[0]*v + c[1]*v^2 + c[2]*v^3) * (1 + k1*s + k2*v*s/100)
//   alpha(v,s) = (c[0] + c[1]*v + c[2]*v^2)      * (1 + k1*s + k2*v*s/100)
//   s = shadow_10 (fraction of pixels with pre-ACR3 < kBlacksShadowThreshold)

struct blacks_betadev_coeff
	{
	real64 c [3];
	real64 k1;
	real64 k2;
	};

static const real64 kBlacksBeta = 1.8844;

static const real64 kBlacksShadowThreshold = 0.10;

static const blacks_betadev_coeff kBlacksNegA =
	{{ 9.2137e-03,  1.5630e-04,  3.1142e-06},  0.0767,  0.6126};

static const blacks_betadev_coeff kBlacksNegAlpha =
	{{ 9.0000e-01, -1.5347e-03,  4.1953e-05}, -0.0051,  0.2545};

static const blacks_betadev_coeff kBlacksPosA =
	{{ 7.4052e-04,  2.0359e-04, -1.3490e-06}, -0.0279,  0.2251};

static const blacks_betadev_coeff kBlacksPosAlpha =
	{{ 9.7522e-01, -1.4207e-03, -1.3409e-05}, -0.0106,  0.1968};

/*****************************************************************************/

} // namespace dng_gtm

#endif // __gtm_data__
