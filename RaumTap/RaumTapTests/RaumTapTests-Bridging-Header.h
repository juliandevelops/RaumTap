//
//  RaumTapTests-Bridging-Header.h
//  RaumTapTests
//
//  Exposes the C ring buffer API to the test target.
//  RTStereoRingBuffer.h is safe to include here because the struct
//  definition (with C11 atomics) is private to RTStereoRingBuffer.c —
//  the header only declares an opaque type and function prototypes.
//

#ifndef RaumTapTests_Bridging_Header_h
#define RaumTapTests_Bridging_Header_h

#include "RTStereoRingBuffer.h"

#endif /* RaumTapTests_Bridging_Header_h */
