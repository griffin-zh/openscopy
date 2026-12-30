/*****************************************************************************/
// Self-contained numeric helpers for dng_gtm. No dng_sdk dependency.
//
// real64 / int32 / Pin_real64 / Max_real64 / Min_real64 mirror the dng_sdk
// definitions but live in the dng_gtm namespace so this leaf lib stays
// portable and free of symbol collisions when dropped into another project.
/*****************************************************************************/

#ifndef __gtm_math__
#define __gtm_math__

namespace dng_gtm {

/*****************************************************************************/

typedef double real64;
typedef int    int32;

/*****************************************************************************/

inline real64 Min_real64 (real64 x, real64 y)
	{
	return (x < y ? x : y);
	}

inline real64 Max_real64 (real64 x, real64 y)
	{
	return (x > y ? x : y);
	}

inline real64 Pin_real64 (real64 min, real64 x, real64 max)
	{
	return Max_real64 (min, Min_real64 (x, max));
	}

/*****************************************************************************/

} // namespace dng_gtm

#endif // __gtm_math__
