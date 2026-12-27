//
//  RaumTap-Bridging-Header.h
//  RaumTap
//
//  Exposes the C audio components to the Swift target.
//
//  IMPORTANT: Only CaptureBridge.h is included here. RTStereoRingBuffer.h
//  is deliberately NOT included — its struct definition uses C11 atomics
//  (<stdatomic.h>) which Swift cannot import. Including it here would
//  break the entire bridging header import, making CaptureBridge and all
//  other C types invisible to Swift.
//
//  The ring buffer is an internal implementation detail of CaptureBridge
//  (held as an opaque pointer). Swift only needs the CaptureBridge API.
//

#ifndef RaumTap_Bridging_Header_h
#define RaumTap_Bridging_Header_h

#include "Audio/CaptureBridge.h"

#endif /* RaumTap_Bridging_Header_h */
