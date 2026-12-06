       >>SOURCE FORMAT IS FREE
*> ===================================================================
*> obs_stub.cbl: no-op stand-ins for the libobs C API (obs/include/obs.h).
*>
*> The default build links these so every CALL "obs_*" in relay.cbl
*> resolves without cmake, g++ or any SDK. `make OBS=1` leaves this file
*> out and links the real libobs.so instead. The program names are the C
*> symbol names (gcobol and cobc both emit PROGRAM-ID obs_x as symbol
*> obs_x), so the CALLs bind to either implementation unchanged.
*>
*> Each stub has no LINKAGE SECTION, so whatever the caller passes is
*> ignored, and GOBACK returns 0 like the real functions do.
*> ===================================================================
IDENTIFICATION DIVISION.
PROGRAM-ID. obs_init.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_init.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_request_begin.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_request_begin.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_attr_str.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_attr_str.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_attr_int.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_attr_int.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_span_begin.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_span_begin.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_span_end.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_span_end.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_event.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_event.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_error.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_error.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_request_end.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_request_end.

IDENTIFICATION DIVISION.
PROGRAM-ID. obs_shutdown.
PROCEDURE DIVISION.
    GOBACK.
END PROGRAM obs_shutdown.
