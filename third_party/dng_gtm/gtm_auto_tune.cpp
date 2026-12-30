/*****************************************************************************/
// Auto-tune implementation. Math ported verbatim from the original
// dng-gui/controller/AutoTone.cpp ComputeAutoTone(). The only differences:
//   - input / output types live in dng_gtm (auto_tune_input / auto_tune_result);
//   - the ACR3 lookup uses dng_gtm::acr3_evaluate (no dng_sdk dependency);
//   - std::clamp replaced with lib-local Min_real64 / Max_real64.
/*****************************************************************************/

#include "gtm_auto_tune.h"

#include "gtm_base_function.h"   // acr3_evaluate
#include "gtm_brightness.h"      // curve, scene_stats

#include <cmath>

namespace dng_gtm {

namespace {

// APEX formula. Returns NaN when EXIF is incomplete.
real64 estimate_lv (const auto_tune_input &in)
	{
	if (in.exposure_time_sec <= 0.0 || in.f_number <= 0.0 || in.iso <= 0.0)
		return std::nan ("");
	return std::log2 ((in.f_number * in.f_number) / in.exposure_time_sec)
		 - std::log2 (in.iso / 100.0);
	}

// LV -> EV bias toward 18% gray, clamped [-0.5, +0.5].
// LV=5 (low light) -> -0.5EV; LV=10 (typical indoor) -> 0; LV=15 -> +0.5EV.
real64 bias_from_lv (real64 lv)
	{
	if (std::isnan (lv)) return 0.0;
	real64 bias = (lv - 10.0) / 5.0 * 0.5;
	return Pin_real64 (-0.5, bias, 0.5);
	}

// Percentile p in [0,1] from a histogram (N bins, float counts/probabilities).
real64 percentile (const float *hist, int32 N, real64 p)
	{
	if (!hist || N <= 0) return 0.0;
	float total = 0.0f;
	for (int32 i = 0; i < N; i++) total += hist [i];
	if (total <= 0.0f) return 0.0;
	float target = total * (float) p;
	float cumsum = 0.0f;
	for (int32 i = 0; i < N; i++)
		{
		cumsum += hist [i];
		if (cumsum >= target) return (real64) i / (real64) (N - 1);
		}
	return 1.0;
	}

// Bimodal (backlight) detection:
//   shadow mass (lowest 25% bins) > 25%
//   AND highlight mass (highest 25% bins) > 25%
//   AND midtone mass (middle 50% bins) < 20%.
bool detect_bimodal (const float *hist, int32 N)
	{
	if (!hist || N < 64) return false;
	float total = 0.0f;
	for (int32 i = 0; i < N; i++) total += hist [i];
	if (total <= 0.0f) return false;

	int32 loEnd   = N / 4;        // [0, 25%)
	int32 hiStart = N * 3 / 4;    // [75%, 100%)

	float shadowMass = 0, midMass = 0, highlightMass = 0;
	for (int32 i = 0;       i < loEnd;   i++) shadowMass    += hist [i];
	for (int32 i = loEnd;   i < hiStart; i++) midMass       += hist [i];
	for (int32 i = hiStart; i < N;       i++) highlightMass += hist [i];
	shadowMass    /= total;
	midMass       /= total;
	highlightMass /= total;

	return shadowMass > 0.25f && highlightMass > 0.25f && midMass < 0.20f;
	}

} // anonymous namespace

/*****************************************************************************/

auto_tune_result auto_tune (const auto_tune_input &input)
	{

	auto_tune_result result;

	if (input.histogram_count <= 0 || input.stats.p98 <= 0.0)
		return result;

	// ----- 1. LV -> bias EV (EXIF missing -> bias = 0) -----
	real64 lv     = estimate_lv (input);
	real64 biasEV = bias_from_lv (lv);

	// ----- 2. Closed-form global exposure -----
	// target mid-gray in linear ACR space = 0.18 * 2^bias_EV
	// exposure_EV = log2(target / scene_mean), clamped [-2, +2].
	// mean (not median): tracks integral energy, more stable for bright/dark scenes.
	real64 sceneMean = input.stats.mean;
	const real64 kEps = 1e-4;
	real64 targetMid  = 0.18 * std::pow (2.0, biasEV);
	real64 exposureEV = 0.0;
	if (sceneMean > kEps)
		{
		exposureEV = Pin_real64 (-2.0, std::log2 (targetMid / sceneMean), 2.0);
		}

	// ----- 3. Extract input percentiles + pre-scale by exposure factor -----
	real64 inP5  = percentile (input.histogram, input.histogram_count, 0.05);
	real64 inP25 = percentile (input.histogram, input.histogram_count, 0.25);
	real64 inP50 = percentile (input.histogram, input.histogram_count, 0.50);
	real64 inP75 = percentile (input.histogram, input.histogram_count, 0.75);
	real64 inP95 = percentile (input.histogram, input.histogram_count, 0.95);

	real64 expScale = std::pow (2.0, exposureEV);
	auto scaleClip  = [&] (real64 v) { return Min_real64 (v * expScale, 1.0); };
	inP5  = scaleClip (inP5);
	inP25 = scaleClip (inP25);
	inP50 = scaleClip (inP50);
	inP75 = scaleClip (inP75);
	inP95 = scaleClip (inP95);

	// content-adaptive stats also scale by exposure
	real64 p98_e      = Min_real64 (input.stats.p98    * expScale, 1.0);
	real64 mean_e     = Min_real64 (input.stats.mean   * expScale, 1.0);
	real64 p95_e      = Min_real64 (input.stats.p95Pre * expScale, 1.0);
	real64 shadow10_e = input.stats.shadow10;   // shadow ratio post-exposure is hard to estimate; keep original

	// ----- 4. Backlight detection -> weight adjustments -----
	bool backlight = detect_bimodal (input.histogram, input.histogram_count);

	real64 wP5  = backlight ? 1.0 : 3.0;   // bimodal: relax P5 so the subject can lift
	real64 wP25 = 1.5;
	real64 wP50 = backlight ? 3.0 : 2.0;   // strongly push subject toward mid
	real64 wP75 = 1.5;
	real64 wP95 = backlight ? 1.5 : 3.0;   // bimodal: relax P95 so background hold doesn't crush subject

	auto score = [&] (real64 c, real64 w, real64 b) -> real64
		{
		scene_stats s;
		s.p98 = p98_e; s.mean = mean_e; s.p95Pre = p95_e;
		s.shadow10 = shadow10_e; s.stdev = 0.0;   // stdev unused by auto-tune
		curve func (c, w, b, s);

		auto evalChain = [&] (real64 x) -> real64
			{
			real64 y = func.Evaluate (x);
			return acr3_evaluate (Min_real64 (y, 1.0));
			};

		real64 oP5  = evalChain (inP5);
		real64 oP25 = evalChain (inP25);
		real64 oP50 = evalChain (inP50);
		real64 oP75 = evalChain (inP75);
		real64 oP95 = evalChain (inP95);

		real64 err = 0.0;
		err += (oP5  - 0.08) * (oP5  - 0.08) * wP5;
		err += (oP25 - 0.25) * (oP25 - 0.25) * wP25;
		err += (oP50 - 0.45) * (oP50 - 0.45) * wP50;
		err += (oP75 - 0.65) * (oP75 - 0.65) * wP75;
		err += (oP95 - 0.90) * (oP95 - 0.90) * wP95;

		err += (c * c + w * w + b * b) * 1e-5;
		return err;
		};

	// ----- 5. Two-stage grid search, range [-50, +50] -----
	real64 bestScore = 1e9;
	real64 bestC = 0.0, bestW = 0.0, bestB = 0.0;

	// Pass 1: coarse, step 10  (11*11*11 = 1331 evals)
	for (real64 c = -50; c <= 50; c += 10)
	for (real64 w = -50; w <= 50; w += 10)
	for (real64 b = -50; b <= 50; b += 10)
		{
		real64 s = score (c, w, b);
		if (s < bestScore) { bestScore = s; bestC = c; bestW = w; bestB = b; }
		}

	// Pass 2: fine, +/-10 around best, step 2, clamp [-50, +50]
	real64 fC = bestC, fW = bestW, fB = bestB;
	bestScore = 1e9;
	for (real64 c = fC - 10; c <= fC + 10; c += 2)
	for (real64 w = fW - 10; w <= fW + 10; w += 2)
	for (real64 b = fB - 10; b <= fB + 10; b += 2)
		{
		real64 cc = Pin_real64 (-50.0, c, 50.0);
		real64 ww = Pin_real64 (-50.0, w, 50.0);
		real64 bb = Pin_real64 (-50.0, b, 50.0);
		real64 s = score (cc, ww, bb);
		if (s < bestScore) { bestScore = s; bestC = cc; bestW = ww; bestB = bb; }
		}

	result.exposure = exposureEV;
	result.contrast = bestC;
	result.whites   = bestW;
	result.blacks   = bestB;
	return result;

	}

/*****************************************************************************/

} // namespace dng_gtm
