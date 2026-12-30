/*****************************************************************************/
// Brightness modulation: maps slider values + scene stats to base-function
// parameters / control points, and orchestrates the per-x pipeline.
//
// Base shapes (BetaDev soft/hard, ACR3, zone-blend Bezier) live in
// gtm_base_function.{h,cpp}; this TU only computes the parameters that
// drive them.
//
// All math is preserved bit-identically from the previous monolithic
// dng_gtm_brightness.cpp / dng_gtm_acr3.cpp.
/*****************************************************************************/

#include "gtm_brightness.h"

#include "gtm_base_function.h"
#include "gtm_data.h"

#include <cmath>

namespace dng_gtm {

/*****************************************************************************/
// Modulation: slider -> betadev parameters
/*****************************************************************************/

namespace {

// Negative Whites (post-ACR3, content-independent).
//   A     = -0.6360 * t^0.4863
//   alpha = 1.9160
//   beta  = 1.0642 - 0.5728 * t        with t = |whites| / 100
betadev_params whites_neg_params (real64 whites)
	{
	betadev_params p;
	real64 t = fabs (whites) / 100.0;
	p.alpha = 1.9160;
	p.beta  = 1.0642 - 0.5728 * t;
	p.A     = -0.6360 * pow (t, 0.4863);
	return p;
	}

// Positive Whites (post-ACR3, content-adaptive on p95_post).
//   A(t,P95) = 1.0608 * t^2.9066 * (1 + 28.2142 * (1-P95)^2.1925)
//   alpha    = 1.2367
//   beta     = max(0.01, -0.6577 + 1.6578*t + 0.8163*(1-P95)/P95 * t)
betadev_params whites_pos_params (real64 whites, real64 p95_post)
	{
	betadev_params p;
	real64 t = whites / 100.0;
	p.alpha = 1.2367;
	p.beta  = -0.6577 + 1.6578 * t
			+ 0.8163 * (1.0 - p95_post)
				/ Max_real64 (p95_post, 1e-6) * t;
	p.beta  = Max_real64 (p.beta, 0.01);
	p.A     = 1.0608 * pow (t, 2.9066)
			* (1.0 + 28.2142
			   * pow (Max_real64 (1.0 - p95_post, 1e-6), 2.1925));
	return p;
	}

// Blacks (pre-ACR3 scene-linear, content-adaptive on shadow_10).
//   coefficients selected by sign of `blacks`; see gtm_data.h.
//   beta is fixed at kBlacksBeta = 1.8844.
betadev_params blacks_params (real64 blacks, real64 shadow10)
	{
	betadev_params p;

	const blacks_betadev_coeff &cA =
		(blacks < 0.0) ? kBlacksNegA : kBlacksPosA;

	const blacks_betadev_coeff &cAlpha =
		(blacks < 0.0) ? kBlacksNegAlpha : kBlacksPosAlpha;

	real64 base_A = (cA.c[0] * blacks
				   + cA.c[1] * blacks * blacks
				   + cA.c[2] * blacks * blacks * blacks);

	p.A = base_A * (1.0 + cA.k1 * shadow10
						 + cA.k2 * blacks * shadow10 / 100.0);

	real64 base_a = cAlpha.c[0]
				  + cAlpha.c[1] * blacks
				  + cAlpha.c[2] * blacks * blacks;

	p.alpha = base_a * (1.0 + cAlpha.k1 * shadow10
							 + cAlpha.k2 * blacks * shadow10 / 100.0);

	p.beta = kBlacksBeta;
	return p;
	}

/*****************************************************************************/
// Modulation: contrast slider + scene stats -> theta[14] (zone-blend control points)
/*****************************************************************************/

// Zone-Blend Contrast (Direction D): 14 free control points (zone-major).
//
//   theta[i] = kThetaBase[i] + (C/100) * scale[zone(i)] * kKappa[i]
//            + (C/100) * kAlphaExtraPerZone[zone(i)] * shadow10 * kKappaExtra[i]
//   scale[z] = kAlpha[z] * (1 + kBeta[z] * feat[z])
//   feat     = (shadow10, mean, stdev, p98)
//
// v8 fitted constants:  4 alpha + 4 beta + 2 alpha_extra (blacks, shadow only).
// See doc/16. zone_blend_contrast.md.

// theta_base fitted offline to SDK ACR3 base curve (max err 0.00127).
static const real64 kThetaBase [14] = {
	0.1183, 0.8515, 0.8368,                  // blacks    p1y, p2y, p3y  (p0y=0 anchor)
	0.4393, 0.4575, 0.8532, 0.9488,          // shadow    p0y, p1y, p2y, p3y
	0.5877, 1.0059, 0.7975, 0.9085,          // highlight p0y, p1y, p2y, p3y
	0.8337, 1.1851, 0.9749                   // whites    p0y, p1y, p2y  (p3y=1 anchor)
	};

// kappa hand-designed shape: dark zones push down, bright zones push up.
static const real64 kKappa [14] = {
	-0.5, -0.7, -0.5,
	 0.0, -0.5, -0.7, -0.3,
	 0.3,  0.7,  0.5,  0.0,
	 0.5,  0.7,  0.5
	};

// v8 second-order push: deep-dark squeeze (peak @ x~0.14, mid reversal)
// gated by shadow_10. Only blacks/shadow zones contribute.
static const real64 kKappaExtra [14] = {
	-2.0,  0.5,  0.0,
	 0.0, -1.5,  0.4,  0.0,
	 0.0,  0.0,  0.0,  0.0,
	 0.0,  0.0,  0.0
	};

// Per-zone fitted constants (4 alpha + 4 beta + 2 alpha_extra).
static const real64 kAlpha [4]              = {  0.3546, -0.1480,  0.1231,  0.2990 };
static const real64 kBeta  [4]              = { -2.0000,  1.9976, -0.5295, -0.8412 };
static const real64 kAlphaExtraPerZone [4]  = {  0.1774, -0.6899,  0.0,     0.0    };

// Zone index for each of the 14 free params.
static const int32 kZoneOf [14] = {
	0, 0, 0,
	1, 1, 1, 1,
	2, 2, 2, 2,
	3, 3, 3
	};

void compute_contrast_theta (real64 contrast,
							  real64 p98,
							  real64 mean,
							  real64 shadow10,
							  real64 stdev,
							  real64 theta [14])
	{

	// 1) Per-zone amplitude scale (content adaptation).
	//    feature mapping: blacks <- shadow_10, shadow <- mean,
	//                     highlight <- stdev, whites <- P98
	real64 feat [4] = { shadow10, mean, stdev, p98 };
	real64 scale [4];
	for (int32 z = 0; z < 4; z++)
		scale [z] = kAlpha [z] * (1.0 + kBeta [z] * feat [z]);

	// 2) Build theta[14] = base + (C/100) * (scale * kappa + alpha_extra * g * kappa_extra)
	real64 c = contrast / 100.0;
	real64 g = shadow10;   // v8 gating signal (only dark scenes activate KAPPA_EXTRA)
	for (int32 i = 0; i < 14; i++)
		theta [i] = kThetaBase [i]
				  + c * scale [kZoneOf [i]] * kKappa [i]
				  + c * kAlphaExtraPerZone [kZoneOf [i]] * g * kKappaExtra [i];

	// 3) v8 hotfix: enforce per-zone control-point monotonicity in theta_14.
	//    Soft monotone penalty in the Python fit allows small reversals at
	//    C=+100; hard clamp here guarantees dy/dx >= 0 in the final curve.
	//
	// blacks   : P0=0 anchor   -> P1 >= 0, P2 >= P1, P3 >= P2
	if (theta [0] <  0.0)        theta [0] = 0.0;
	if (theta [1] <  theta [0])  theta [1] = theta [0];
	if (theta [2] <  theta [1])  theta [2] = theta [1];
	// shadow   : P1 >= P0, P2 >= P1, P3 >= P2  (P0 free, blend handles continuity)
	if (theta [4] <  theta [3])  theta [4] = theta [3];
	if (theta [5] <  theta [4])  theta [5] = theta [4];
	if (theta [6] <  theta [5])  theta [6] = theta [5];
	// highlight
	if (theta [8] <  theta [7])  theta [8] = theta [7];
	if (theta [9] <  theta [8])  theta [9] = theta [8];
	if (theta [10] < theta [9])  theta [10] = theta [9];
	// whites   : P3=1 anchor   -> P2 <= 1, P1 <= P2, P0 <= P1
	if (theta [13] > 1.0)        theta [13] = 1.0;
	if (theta [12] > theta [13]) theta [12] = theta [13];
	if (theta [11] > theta [12]) theta [11] = theta [12];

	}

} // anonymous namespace

/*****************************************************************************/
// curve class
/*****************************************************************************/

curve::curve (real64 contrast,
			  real64 whites,
			  real64 blacks,
			  const scene_stats &stats,
			  bool passthrough)

	:	fContrast    (contrast)
	,	fWhites      (whites)
	,	fBlacks      (blacks)
	,	fP95Post     (acr3_evaluate (Pin_real64 (0.0, stats.p95Pre, 1.0)))
	,	fShadow10    (stats.shadow10)
	,	fPassthrough (passthrough)

	{

	if (fContrast != 0.0)
		{
		compute_contrast_theta (fContrast,
								stats.p98,
								stats.mean,
								stats.shadow10,
								stats.stdev,
								fTheta);
		}

	if (fWhites < 0.0)
		{
		fWhitesNegParams = whites_neg_params (fWhites);
		}
	else if (fWhites > 0.0)
		{
		fWhitesPosParams = whites_pos_params (fWhites, fP95Post);
		}

	if (fBlacks != 0.0)
		{
		fBlacksParams = blacks_params (fBlacks, fShadow10);
		}

	}

/*****************************************************************************/

real64 curve::Evaluate (real64 x) const
	{

	x = Pin_real64 (0.0, x, 1.0);

	// Passthrough mode: return pre-ACR3 scene-linear value directly.
	if (fPassthrough)
		return x;

	// 1. Blacks: content-adaptive BetaDev in pre-ACR3 scene-linear space.
	if (fBlacks != 0.0)
		x = betadev_hard (x,
						  fBlacksParams.A,
						  fBlacksParams.alpha,
						  fBlacksParams.beta);

	// 2. Tone curve: zone-blend contrast or plain ACR3.
	real64 y;
	if (fContrast != 0.0)
		y = zone_blend_evaluate (x, fTheta);
	else
		y = acr3_evaluate (x);

	// 3. Negative Whites: BetaDev (soft) in post-ACR3 space.
	if (fWhites < 0.0)
		{
		y = betadev_soft (y,
						  fWhitesNegParams.A,
						  fWhitesNegParams.alpha,
						  fWhitesNegParams.beta);
		y = Pin_real64 (0.0, y, 1.0);
		}

	// 4. Positive Whites: BetaDev (soft) in post-ACR3 space.
	if (fWhites > 0.0)
		{
		y = betadev_soft (y,
						  fWhitesPosParams.A,
						  fWhitesPosParams.alpha,
						  fWhitesPosParams.beta);
		y = Pin_real64 (0.0, y, 1.0);
		}

	return Pin_real64 (0.0, y, 1.0);

	}

/*****************************************************************************/

real64 curve::EvaluateBlacksOnly (real64 x,
								  real64 blacks,
								  real64 shadow10)
	{
	if (blacks == 0.0)
		return x;
	betadev_params bp = blacks_params (blacks, shadow10);
	return betadev_hard (x, bp.A, bp.alpha, bp.beta);
	}

/*****************************************************************************/

void curve::GetZoneBlendControlPoints (real64 contrast,
									   real64 p98,
									   real64 mean,
									   real64 shadow10,
									   real64 stdev,
									   real64 zoneA  [4],
									   real64 zoneB  [4],
									   real64 ctrlPx [4][4],
									   real64 ctrlPy [4][4])
	{

	static const real64 kZA [4] = { 0.0, 0.0, 0.25, 0.5 };
	static const real64 kZB [4] = { 0.5, 0.75, 1.0,  1.0 };

	real64 theta [14];
	compute_contrast_theta (contrast, p98, mean, shadow10, stdev, theta);

	real64 zy [4][4] = {
		{ 0.0,        theta [0], theta [1], theta [2]  },
		{ theta [3],  theta [4], theta [5], theta [6]  },
		{ theta [7],  theta [8], theta [9], theta [10] },
		{ theta [11], theta [12], theta [13], 1.0      }
		};

	for (int32 z = 0; z < 4; z++)
		{
		real64 a = kZA [z];
		real64 b = kZB [z];
		real64 h = b - a;
		zoneA [z] = a;
		zoneB [z] = b;
		for (int32 k = 0; k < 4; k++)
			{
			ctrlPx [z][k] = a + (h * (real64) k) / 3.0;
			ctrlPy [z][k] = zy [z][k];
			}
		}

	}

/*****************************************************************************/

} // namespace dng_gtm
