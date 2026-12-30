/*****************************************************************************/
// Brightness modulation for dng_gtm.
//
// This TU owns "how slider values + scene stats map to base-function
// control points / parameters":
//
//   whites slider + (optional p95_post) -> betadev_soft (A, alpha, beta)
//   blacks slider + shadow10            -> betadev_hard (A, alpha, beta)
//   contrast slider + scene_stats       -> theta[14] for zone_blend_evaluate
//
// The actual base shapes (BetaDev soft/hard, zone-blend Bezier) live in
// gtm_base_function.{h,cpp}.  Pipeline:
//
//   Blacks(pre-ACR3) -> Contrast-modified ACR3 (or plain ACR3)
//   -> NEG Whites(post-ACR3) -> POS Whites(post-ACR3)
/*****************************************************************************/

#ifndef __gtm_brightness__
#define __gtm_brightness__

#include "gtm_math.h"

namespace dng_gtm {

/*****************************************************************************/

// Scene statistics driving the content-adaptive Contrast/Whites/Blacks terms.
// Computed by the host on the pre-tone-curve luminance (green channel).

struct scene_stats
	{
	real64 p98      = 0.5;
	real64 mean     = 0.25;
	real64 p95Pre   = 0.5;
	real64 shadow10 = 0.0;   // fraction of pixels below kBlacksShadowThreshold
	real64 stdev    = 0.0;   // green-channel std (zone-blend highlight modulation)
	};

/*****************************************************************************/

// Parameters for a BetaDev shape (Whites neg/pos, Blacks).

struct betadev_params
	{
	real64 A     = 0.0;
	real64 alpha = 0.0;
	real64 beta  = 0.0;
	};

/*****************************************************************************/

class curve
	{

	private:

		real64 fContrast;
		real64 fWhites;
		real64 fBlacks;
		real64 fP95Post;        // precomputed = acr3_evaluate (clamp01 (stats.p95Pre))
		real64 fShadow10;
		bool   fPassthrough;

		// Precomputed modulation outputs (used when corresponding slider != 0).
		real64         fTheta [14] = {};   // contrast zone-blend control points
		betadev_params fWhitesNegParams;   // when fWhites < 0
		betadev_params fWhitesPosParams;   // when fWhites > 0
		betadev_params fBlacksParams;      // when fBlacks != 0

	public:

		curve (real64 contrast,
			   real64 whites,
			   real64 blacks,
			   const scene_stats &stats,
			   bool passthrough = false);

		bool IsIdentity () const
			{
			return (fContrast == 0.0 && fWhites == 0.0 && fBlacks == 0.0);
			}

		real64 Evaluate (real64 x) const;

		// Standalone Blacks evaluation — applies ONLY the Blacks BetaDev step
		// (pre-ACR3 scene-linear), without the subsequent ACR3 base curve.
		// Used by debug-dump "After Black" so Blacks=0 yields identity.

		static real64 EvaluateBlacksOnly (real64 x,
										  real64 blacks,
										  real64 shadow10);

		// GUI visualization: report the 4-zone Bezier control points (zone-major)
		// after contrast modulation. Pass contrast=0 to fetch the baseline.
		// Zone order: 0=blacks, 1=shadow, 2=highlight, 3=whites.

		static void GetZoneBlendControlPoints (real64 contrast,
											   real64 p98,
											   real64 mean,
											   real64 shadow10,
											   real64 stdev,
											   real64 zoneA  [4],
											   real64 zoneB  [4],
											   real64 ctrlPx [4][4],
											   real64 ctrlPy [4][4]);

	};

/*****************************************************************************/

} // namespace dng_gtm

#endif // __gtm_brightness__
