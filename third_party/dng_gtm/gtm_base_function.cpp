/*****************************************************************************/
// Base function implementations (shapes only, no slider dependency).
//
// All math is verbatim from the previous dng_gtm_acr3.cpp + the BetaDev /
// zone-blend helpers extracted from dng_gtm_brightness.cpp. The split is
// purely organizational: this TU holds "what the curves look like given
// parameters/control points"; gtm_brightness.cpp holds "how slider values
// map to those parameters/control points".
/*****************************************************************************/

#include "gtm_base_function.h"

#include <cmath>

namespace dng_gtm {

/*****************************************************************************/
// ACR3 base tone curve
/*****************************************************************************/

// 13 control points (8 free + 3 C1-constrained + 2 endpoints).

static const real64 kACR3BezierPx [] =
	{
	0.000000, 0.036309, 0.114773,  // P0, P1, P2
	0.126463,                       // J1
	0.138152,                       // P4  (C1: 2*J1 - P2)
	0.191785,                       // P5
	0.275141,                       // J2
	0.358498,                       // P7  (C1: 2*J2 - P5)
	0.470605,                       // P8
	0.630587,                       // J3
	0.790570,                       // P10 (C1: 2*J3 - P8)
	0.946616,                       // P11
	1.000000                        // P12
	};

static const real64 kACR3BezierPy [] =
	{
	0.000000, 0.016181, 0.235330,
	0.263371,
	0.291413,
	0.433905,
	0.560893,
	0.687882,
	0.803973,
	0.887474,
	0.970976,
	0.992392,
	1.000000
	};

// Segment i uses control points [base..base+3]:
//   Seg 0: P0  P1  P2  J1  (indices 0,1,2,3)
//   Seg 1: J1  P4  P5  J2  (indices 3,4,5,6)
//   Seg 2: J2  P7  P8  J3  (indices 6,7,8,9)
//   Seg 3: J3  P10 P11 P12 (indices 9,10,11,12)

static const int32 kACR3SegBase [] = { 0, 3, 6, 9 };

// Joint x-values for segment lookup.
static const real64 kACR3JointX [] =
	{ 0.126463, 0.275141, 0.630587 };

static real64 ACR3BezierEvalSeg (real64 x,
								  int32 seg,
								  const real64 *px,
								  const real64 *py)
	{

	int32 base = kACR3SegBase [seg];

	real64 p0x = px [base    ];
	real64 p1x = px [base + 1];
	real64 p2x = px [base + 2];
	real64 p3x = px [base + 3];

	real64 p0y = py [base    ];
	real64 p1y = py [base + 1];
	real64 p2y = py [base + 2];
	real64 p3y = py [base + 3];

	// Newton-Raphson: solve x(t) for t.

	real64 t = (x - p0x) / Max_real64 (p3x - p0x, 1e-15);

	for (int32 i = 0; i < 6; i++)
		{

		real64 u = 1.0 - t;

		real64 xt = u*u*u*p0x + 3.0*u*u*t*p1x
				  + 3.0*u*t*t*p2x + t*t*t*p3x;

		real64 dxt = 3.0*u*u*(p1x - p0x) + 6.0*u*t*(p2x - p1x)
				   + 3.0*t*t*(p3x - p2x);

		if (fabs (dxt) < 1e-15) break;

		t -= (xt - x) / dxt;

		t = Pin_real64 (0.0, t, 1.0);

		}

	real64 u = 1.0 - t;

	return u*u*u*p0y + 3.0*u*u*t*p1y
		 + 3.0*u*t*t*p2y + t*t*t*p3y;

	}

/*****************************************************************************/

real64 acr3_evaluate (real64 x)
	{

	if (x <= 0.0) return 0.0;
	if (x >= 1.0) return 1.0;

	int32 seg = 0;

	if      (x >= kACR3JointX [2]) seg = 3;
	else if (x >= kACR3JointX [1]) seg = 2;
	else if (x >= kACR3JointX [0]) seg = 1;

	return ACR3BezierEvalSeg (x, seg, kACR3BezierPx, kACR3BezierPy);

	}

/*****************************************************************************/

real64 acr3_evaluate_inverse (real64 y)
	{

	if (y <= 0.0) return 0.0;
	if (y >= 1.0) return 1.0;

	static const real64 kJointY [] =
		{ 0.263371, 0.560893, 0.887474 };

	int32 seg = 0;

	if      (y >= kJointY [2]) seg = 3;
	else if (y >= kJointY [1]) seg = 2;
	else if (y >= kJointY [0]) seg = 1;

	return ACR3BezierEvalSeg (y, seg, kACR3BezierPy, kACR3BezierPx);

	}

/*****************************************************************************/
// BetaDev shapes
/*****************************************************************************/

real64 betadev_soft (real64 x, real64 A, real64 alpha, real64 beta)
	{

	if (x <= 0.0 || x >= 1.0)
		return x;

	real64 dev = A * pow (x, alpha) * pow (1.0 - x, beta);

	if (dev > 0.0)
		{
		real64 headroom = 1.0 - x;
		dev = headroom * tanh (dev / headroom);
		}
	else if (dev < 0.0)
		{
		dev = -x * tanh (-dev / x);
		}

	return x + dev;

	}

/*****************************************************************************/

real64 betadev_hard (real64 x, real64 A, real64 alpha, real64 beta)
	{

	real64 xs = Max_real64 (x, 1e-12);

	real64 dev = A * pow (xs, alpha) * pow (1.0 - xs, beta);

	return Pin_real64 (0.0, x + dev, 1.0);

	}

/*****************************************************************************/
// Zone-blend cubic Bezier (Contrast)
/*****************************************************************************/

// Zone metadata.
//   blacks    [0,    0.5]   center 0,     radius 0.5
//   shadow    [0,    0.75]  center 0.375, radius 0.375
//   highlight [0.25, 1]     center 0.625, radius 0.375
//   whites    [0.5,  1]     center 1,     radius 0.5

static const real64 kZoneCenter [4] = { 0.0,    0.375,  0.625,  1.0   };
static const real64 kZoneRadius [4] = { 0.5,    0.375,  0.375,  0.5   };
static const real64 kZoneA      [4] = { 0.0,    0.0,    0.25,   0.5   };
static const real64 kZoneB      [4] = { 0.5,    0.75,   1.0,    1.0   };

real64 zone_blend_evaluate (real64 x, const real64 theta [14])
	{

	if (x <= 0.0) return 0.0;
	if (x >= 1.0) return 1.0;

	// Partition-of-unity weights at x (Wendland C2 bump, normalized).
	real64 w [4];
	real64 wsum = 0.0;
	for (int32 z = 0; z < 4; z++)
		{
		real64 d = (x - kZoneCenter [z]) / kZoneRadius [z];
		real64 wh = 1.0 - d*d;
		wh = (wh > 0.0) ? wh*wh : 0.0;
		w [z] = wh;
		wsum += wh;
		}
	if (wsum < 1e-12) wsum = 1.0;
	real64 inv_wsum = 1.0 / wsum;
	for (int32 z = 0; z < 4; z++)
		w [z] *= inv_wsum;

	// Per-zone cubic Bezier eval, closed-form t = (x-a)/(b-a).
	// Zone control-y arrays (P0=0 anchor for blacks, P3=1 anchor for whites).
	real64 zy [4][4] = {
		{ 0.0,         theta [0], theta [1], theta [2]  },
		{ theta [3],   theta [4], theta [5], theta [6]  },
		{ theta [7],   theta [8], theta [9], theta [10] },
		{ theta [11],  theta [12], theta [13], 1.0      }
		};

	real64 y = 0.0;
	for (int32 z = 0; z < 4; z++)
		{
		real64 t = (x - kZoneA [z]) / (kZoneB [z] - kZoneA [z]);
		if (t < 0.0) t = 0.0; else if (t > 1.0) t = 1.0;
		real64 u = 1.0 - t;
		real64 yz = u*u*u           * zy [z][0]
				  + 3.0 * u*u * t   * zy [z][1]
				  + 3.0 * u * t*t   * zy [z][2]
				  + t*t*t           * zy [z][3];
		y += w [z] * yz;
		}

	return Pin_real64 (0.0, y, 1.0);

	}

/*****************************************************************************/

real64 zone_weight_hat (int32 zone, real64 x)
	{
	real64 d = (x - kZoneCenter [zone]) / kZoneRadius [zone];
	real64 w = 1.0 - d * d;
	return (w > 0.0) ? w * w : 0.0;
	}

/*****************************************************************************/

} // namespace dng_gtm
