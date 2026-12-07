       >>SOURCE FORMAT IS FREE
*> ===================================================================
*> couple-relay : a tiny MCP server written in COBOL (gcobol / GCC 16)
*>
*> Speaks MCP "Streamable HTTP" in stateless JSON mode: every request
*> is one HTTP POST carrying one JSON-RPC message, answered with one
*> application/json response. No SSE, no sessions.
*>
*> One process handles one HTTP connection on stdin/stdout. socat does
*> the listening and forks us per connection (see run.sh); flock
*> serializes access to the message file.
*>
*> Identity comes from the URL: /mcp/<token>. relay.conf maps the two
*> tokens to two names, so each AI can only post as its own human and
*> only ever talks to the other one.
*>
*> Tools:  post_message   -> leave a note for the partner side
*>         read_messages  -> read inbox / sent / all
*>
*> Also: GET /healthz (unauthenticated liveness + storage check), and
*> optional OpenTelemetry/Sentry via libobs (CALL "obs_*"; no-op stubs
*> unless built with make OBS=1). Only allow-listed, non-sensitive values
*> are ever handed to obs_*; never the URL path, tokens or note content.
*> ===================================================================
IDENTIFICATION DIVISION.
PROGRAM-ID. relay.

ENVIRONMENT DIVISION.
INPUT-OUTPUT SECTION.
FILE-CONTROL.
    SELECT CONF-FILE ASSIGN TO "relay.conf"
        ORGANIZATION IS LINE SEQUENTIAL
        FILE STATUS IS WS-CONF-ST.
    SELECT OPTIONAL MSG-FILE ASSIGN TO "relay.dat"
        ORGANIZATION IS LINE SEQUENTIAL
        FILE STATUS IS WS-MSG-ST.

DATA DIVISION.
FILE SECTION.
FD CONF-FILE.
01 CONF-REC                    PIC X(256).

FD MSG-FILE.
01 MSG-REC.
   05 MR-ID                    PIC 9(8).
   05 MR-FROM                  PIC X(16).
   05 MR-TO                    PIC X(16).
   05 MR-TS                    PIC X(25).
   05 MR-JLEN                  PIC 9(5).
   05 MR-JSON                  PIC X(4600).

WORKING-STORAGE SECTION.
*> ---------------- configuration ----------------
01 WS-CONF-ST                  PIC XX.
01 WS-MSG-ST                   PIC XX.
01 WS-CONF-EOF                 PIC X.
01 WS-NCONF                    PIC 9 VALUE 0.
01 WS-NAMES.
   05 WS-NAME                  PIC X(16) OCCURS 2 TIMES.
01 WS-TOKENS.
   05 WS-TOKEN                 PIC X(128) OCCURS 2 TIMES.
01 WS-CF-NAME                  PIC X(64).
01 WS-CF-TOKEN                 PIC X(200).
01 WS-TOK-LEN                  PIC 9(4).
01 WS-ME                       PIC X(16).
01 WS-PEER                     PIC X(16).
01 WS-OTHER                    PIC 9.
01 WS-EXPECT                   PIC X(512).
01 WS-MIN-TOKEN                PIC 9(4) VALUE 24.

*> ---------------- Host / Origin validation (DNS rebinding) ----------------
*> allow-host / allow-origin lines in relay.conf; entries are lower-case.
01 WS-NHOSTS                   PIC 9 VALUE 0.
01 WS-ALLOW-HOSTS.
   05 WS-ALLOW-HOST            PIC X(128) OCCURS 4 TIMES.
01 WS-NORIGINS                 PIC 9 VALUE 0.
01 WS-ALLOW-ORIGINS.
   05 WS-ALLOW-ORIGIN          PIC X(128) OCCURS 4 TIMES.
01 WS-HOST                     PIC X(128) VALUE SPACES.
01 WS-ORIGIN                   PIC X(128) VALUE SPACES.
01 WS-HVAL                     PIC X(128).
01 WS-HVAL2                    PIC X(128).
01 WS-HPOS                     PIC 9(5).
01 WS-HLEN                     PIC 9(5).
01 WS-FORBIDDEN                PIC X.
01 WS-HIT                      PIC X.
01 WS-OSCHEME                  PIC X(128).
01 WS-OREST                    PIC X(128).
01 WS-OHOST                    PIC X(128).

*> ---------------- raw I/O via libc read/write ----------------
01 WS-FD-IN                    PIC S9(9)  COMP-5 VALUE 0.
01 WS-FD-OUT                   PIC S9(9)  COMP-5 VALUE 1.
01 WS-IO-OP                    PIC X.
01 WS-CH2                      PIC X.
01 WS-IN-EOF                   PIC X VALUE "N".

*> ---------------- HTTP request ----------------
01 WS-LINE                     PIC X(8192).
01 WS-LINE-LEN                 PIC S9(9) COMP-5.
01 WS-HDRS-DONE                PIC X.
01 WS-HDR-N                    PIC 9(4) VALUE 0.
01 WS-HTTP-METHOD              PIC X(16).
01 WS-HTTP-PATH                PIC X(512).
01 WS-HTTP-VER                 PIC X(32).
01 WS-PATH-ONLY                PIC X(512).
01 WS-HDR-NAME                 PIC X(64).
01 WS-HDR-UP                   PIC X(64).
01 WS-HDR-VAL                  PIC X(256).
01 WS-CLEN                     PIC 9(9) VALUE 0.
01 WS-CL-TXT                  PIC X(256).
01 WS-CL-D                    PIC 9(4).
01 WS-MAX-BODY                 PIC 9(7) VALUE 16384.
*> body buffer is a little larger than the cap so scans may peek past
*> the end without ever leaving the field.
01 WS-BODY                     PIC X(16400).
01 WS-BODY-LEN                 PIC S9(9) COMP-5 VALUE 0.

*> ---------------- minimal JSON key lookup ----------------
01 WS-KEY                      PIC X(32).
01 WS-KEY-LEN                  PIC S9(9) COMP-5.
01 WS-SCAN-FROM                PIC S9(9) COMP-5 VALUE 1.
01 WS-FOUND                    PIC X.
01 WS-VAL                      PIC X(8000).
01 WS-VAL-LEN                  PIC S9(9) COMP-5.
01 WS-VAL-START                PIC S9(9) COMP-5.
*> S = string (raw, still JSON-escaped)  R = number/true/false/null
*> O = object/array  X = malformed
01 WS-VAL-TYPE                 PIC X.
01 WS-I                        PIC 9(7).
01 WS-K                        PIC 9(7).
01 WS-CTRL-CHARS               PIC X(32) VALUE
    X"000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F".
01 WS-SPACES-32                PIC X(32) VALUE SPACES.

*> ---------------- JSON-RPC ----------------
01 WS-RPC-METHOD               PIC X(64).
01 WS-ID                       PIC X(200).
01 WS-ID-LEN                   PIC 9(7).
01 WS-ID-TYPE                  PIC X.
01 WS-PROTO                    PIC X(32).
01 WS-TOOL                     PIC X(64).
01 WS-ERR-CODE                 PIC X(8).
01 WS-ERRTXT                   PIC X(200).
01 WS-PARAMS-AT                PIC 9(7).
01 WS-ARGS-AT                  PIC 9(7).

*> ---------------- tool arguments ----------------
01 WS-ARG-MAX                  PIC 9(5).
01 WS-ARG-OK                   PIC X.
01 WS-FRAG                     PIC X(4600).
01 WS-FRAG-P                   PIC 9(5).
01 WS-BOX                      PIC X(8).
01 WS-SINCE                    PIC 9(8).
01 WS-LIMIT                    PIC 9(4).
01 WS-DIGITS-OK                PIC X.

*> ---------------- message store ----------------
01 WS-MSG-EOF                  PIC X.
01 WS-LAST-ID                  PIC 9(8).
01 WS-NEW-ID                   PIC 9(8).
01 WS-MATCHES                  PIC 9(8).
01 WS-SKIP                     PIC 9(8).
01 WS-SEEN                     PIC 9(8).
01 WS-EMITTED                  PIC 9(4).
01 WS-MATCH                    PIC X.
01 WS-CD                       PIC X(21).
01 WS-TS                       PIC X(25).
*> relrec (src/record.cbl) interface
01 WS-RR-OP                    PIC X.
01 WS-RR-RC                    PIC S9(9) COMP-5.
01 WS-RR-ID                    PIC S9(9) COMP-5.
01 WS-RR-JLEN                  PIC S9(9) COMP-5.
01 WS-RR-FROM                  PIC X(16).
01 WS-RR-TO                    PIC X(16).
01 WS-RR-TS                    PIC X(25).
01 WS-RR-JSON                  PIC X(4600).
01 WS-RR-TXT                   PIC X(9).

*> ---------------- output ----------------
01 WS-SC                       PIC X(100000).
01 WS-SC-P                     PIC 9(7).
01 WS-SC-LEN                   PIC 9(7).
01 WS-OUT                      PIC X(320000).
01 WS-OP                       PIC 9(7).
01 WS-OUT-LEN                  PIC S9(9) COMP-5 VALUE 0.
01 WS-RESP                     PIC X(320600).
01 WS-RESP-LEN                 PIC S9(9) COMP-5.
01 WS-STATUS                   PIC X(40).
01 WS-EXTRA-HDR                PIC X(100).
01 WS-NUM                      PIC S9(9) COMP-5.
01 WS-NUM-TXT                  PIC X(9).

*> ---------------- version stamp: WS-VERSION, WS-VERSION-Z, WS-VERSION-LEN
*> generated by make (build/version.cpy) from scripts/version.sh
COPY "version.cpy".

*> ---------------- health check ----------------
01 WS-HEALTH                   PIC X VALUE "N".
01 WS-HEALTH-REASON            PIC X(8) VALUE SPACES.

*> ---------------- observability (libobs) ----------------
01 WS-TRACEPARENT              PIC X(64) VALUE SPACES.
01 WS-TP-LEN                   PIC S9(9) COMP-5 VALUE 0.
01 WS-OBS-KEY                  PIC X(32).
01 WS-OBS-VAL                  PIC X(64).
01 WS-OBS-LEN                  PIC S9(9) COMP-5 VALUE 0.
01 WS-OBS-INT                  PIC S9(18) COMP-5 VALUE 0.
01 WS-OBS-CODE                 PIC X(32).
01 WS-OBS-MSG                  PIC X(120).
01 WS-OBS-MSGLEN               PIC S9(9) COMP-5 VALUE 0.
01 WS-OBS-HTTP                 PIC S9(9) COMP-5 VALUE 0.
01 WS-OBS-ERR                  PIC S9(9) COMP-5 VALUE 0.
*> names and keys handed to C must be NUL-terminated
01 WS-SP-SCAN                  PIC X(17) VALUE Z"relay.store.scan".
01 WS-SP-APPEND                PIC X(19) VALUE Z"relay.store.append".
01 WS-EV-TOOBIG                PIC X(24) VALUE Z"relay.record.too_large".
01 WS-ENV-RELEASE              PIC X(12) VALUE Z"OBS_RELEASE".
01 WS-CONF-OPEN-ST             PIC XX VALUE "00".
01 WS-NREC                     PIC 9(8) VALUE 0.

PROCEDURE DIVISION.
MAIN-PARA.
    PERFORM OBS-START
    PERFORM LOAD-CONF
    PERFORM READ-REQUEST
    PERFORM OBS-BEGIN
    PERFORM HANDLE-HTTP
    PERFORM OBS-STOP
    STOP RUN.

*> ===================================================================
*> observability helpers. Every obs_* function returns int 0 and gcobol
*> copies that into RETURN-CODE, so OBS-STOP resets it before STOP RUN.
*> ===================================================================
OBS-START.
    *> the shim reads OBS_RELEASE for service.version / Sentry release;
    *> overwrite so it always agrees with serverInfo.version and /healthz
    CALL "setenv" USING BY REFERENCE WS-ENV-RELEASE
                        BY REFERENCE WS-VERSION-Z BY VALUE 1
    END-CALL
    CALL "obs_init"
    END-CALL.

OBS-BEGIN.
    CALL "obs_request_begin" USING BY REFERENCE WS-TRACEPARENT
                                   BY VALUE WS-TP-LEN
    END-CALL.

OBS-STOP.
    CALL "obs_shutdown"
    END-CALL
    MOVE 0 TO RETURN-CODE.

*> in: WS-OBS-KEY (NUL-terminated), WS-OBS-VAL (no spaces inside)
OBS-STR.
    MOVE 0 TO WS-OBS-LEN
    INSPECT WS-OBS-VAL TALLYING WS-OBS-LEN
        FOR CHARACTERS BEFORE INITIAL SPACE
    IF WS-OBS-LEN > 0
        CALL "obs_attr_str" USING BY REFERENCE WS-OBS-KEY
                                  BY REFERENCE WS-OBS-VAL
                                  BY VALUE WS-OBS-LEN
        END-CALL
    END-IF.

*> in: WS-OBS-KEY, WS-OBS-INT
OBS-INT.
    CALL "obs_attr_int" USING BY REFERENCE WS-OBS-KEY
                              BY VALUE WS-OBS-INT
    END-CALL.

*> in: WS-OBS-CODE (NUL-terminated stable code), WS-OBS-MSG (fixed text)
*> Reports at most once per request.
OBS-ERROR.
    IF WS-OBS-ERR = 0
        MOVE 1 TO WS-OBS-ERR
        MOVE 0 TO WS-OBS-MSGLEN
        INSPECT WS-OBS-MSG TALLYING WS-OBS-MSGLEN
            FOR CHARACTERS BEFORE INITIAL "  "
        CALL "obs_error" USING BY REFERENCE WS-OBS-CODE
                               BY REFERENCE WS-OBS-MSG
                               BY VALUE WS-OBS-MSGLEN
        END-CALL
    END-IF.

*> request-level attributes, once the route is known
OBS-REQUEST-ATTRS.
    *> method: only well-known verbs, never client-controlled text
    MOVE SPACES TO WS-OBS-VAL
    EVALUATE WS-HTTP-METHOD
        WHEN "GET"     MOVE "GET"     TO WS-OBS-VAL
        WHEN "POST"    MOVE "POST"    TO WS-OBS-VAL
        WHEN "DELETE"  MOVE "DELETE"  TO WS-OBS-VAL
        WHEN "PUT"     MOVE "PUT"     TO WS-OBS-VAL
        WHEN "PATCH"   MOVE "PATCH"   TO WS-OBS-VAL
        WHEN "HEAD"    MOVE "HEAD"    TO WS-OBS-VAL
        WHEN "OPTIONS" MOVE "OPTIONS" TO WS-OBS-VAL
        WHEN OTHER     MOVE "_OTHER"  TO WS-OBS-VAL
    END-EVALUATE
    MOVE Z"http.request.method" TO WS-OBS-KEY
    PERFORM OBS-STR
    *> route: fixed templates, never the real path
    MOVE SPACES TO WS-OBS-VAL
    EVALUATE TRUE
        WHEN WS-HEALTH = "Y"
            MOVE "/healthz" TO WS-OBS-VAL
        WHEN WS-PATH-ONLY(1:5) = "/mcp/"
            MOVE "/mcp/{token}" TO WS-OBS-VAL
    END-EVALUATE
    MOVE Z"http.route" TO WS-OBS-KEY
    PERFORM OBS-STR
    IF WS-ME NOT = SPACES
        MOVE WS-ME TO WS-OBS-VAL
        MOVE Z"relay.caller" TO WS-OBS-KEY
        PERFORM OBS-STR
    END-IF
    *> operational problem on every non-health request while the config
    *> is bad (a normal 404 is not an error, a broken server is)
    IF WS-NCONF NOT = 2 AND WS-HEALTH NOT = "Y"
        MOVE Z"config.invalid" TO WS-OBS-CODE
        MOVE SPACES TO WS-OBS-MSG
        STRING "relay.conf did not yield two valid users, open status "
                   DELIMITED BY SIZE
               WS-CONF-OPEN-ST DELIMITED BY SIZE
               INTO WS-OBS-MSG
        END-STRING
        PERFORM OBS-ERROR
    END-IF.

*> store I/O went wrong: WS-OBS-CODE set by caller, status in WS-MSG-ST
OBS-STORE-ERROR.
    MOVE SPACES TO WS-OBS-MSG
    STRING "relay.dat I/O failed, file status " DELIMITED BY SIZE
           WS-MSG-ST DELIMITED BY SIZE
           INTO WS-OBS-MSG
    END-STRING
    PERFORM OBS-ERROR.

*> after OPEN INPUT MSG-FILE: report a hard open failure (status "05" for
*> an absent optional file is fine). Behaviour is unchanged: callers treat
*> the store as empty exactly as before.
OBS-CHECK-OPEN.
    IF WS-MSG-ST(1:1) NOT = "0"
        MOVE Z"storage.open_failed" TO WS-OBS-CODE
        PERFORM OBS-STORE-ERROR
    END-IF.

*> after a READ: anything but ok (0x) or end of file (1x) is an I/O error
OBS-CHECK-READ.
    IF WS-MSG-ST(1:1) NOT = "0" AND WS-MSG-ST(1:1) NOT = "1"
        MOVE Z"storage.read_failed" TO WS-OBS-CODE
        PERFORM OBS-STORE-ERROR
    END-IF.

*> ===================================================================
*> configuration: relay.conf: two lines "<name> <token>", plus optional
*> "allow-host <host>" and "allow-origin <origin>" lines (max 4 each)
*> ===================================================================
LOAD-CONF.
    MOVE 0 TO WS-NCONF
    OPEN INPUT CONF-FILE
    MOVE WS-CONF-ST TO WS-CONF-OPEN-ST
    IF WS-CONF-ST = "00"
        MOVE "N" TO WS-CONF-EOF
        PERFORM UNTIL WS-CONF-EOF = "Y"
            READ CONF-FILE
                AT END MOVE "Y" TO WS-CONF-EOF
                NOT AT END PERFORM PARSE-CONF-LINE
            END-READ
        END-PERFORM
        CLOSE CONF-FILE
    END-IF.

PARSE-CONF-LINE.
    IF CONF-REC NOT = SPACES AND CONF-REC(1:1) NOT = "#"
        MOVE SPACES TO WS-CF-NAME WS-CF-TOKEN
        UNSTRING CONF-REC DELIMITED BY ALL SPACE
            INTO WS-CF-NAME WS-CF-TOKEN
        END-UNSTRING
        MOVE 0 TO WS-TOK-LEN
        INSPECT WS-CF-TOKEN TALLYING WS-TOK-LEN
            FOR CHARACTERS BEFORE INITIAL SPACE
        EVALUATE TRUE
            WHEN WS-CF-NAME = "allow-host"
                IF WS-NHOSTS < 4 AND WS-TOK-LEN > 0 AND WS-TOK-LEN <= 128
                    ADD 1 TO WS-NHOSTS
                    MOVE FUNCTION LOWER-CASE(WS-CF-TOKEN(1:WS-TOK-LEN))
                        TO WS-ALLOW-HOST(WS-NHOSTS)
                END-IF
            WHEN WS-CF-NAME = "allow-origin"
                IF WS-NORIGINS < 4 AND WS-TOK-LEN > 0 AND WS-TOK-LEN <= 128
                    ADD 1 TO WS-NORIGINS
                    MOVE FUNCTION LOWER-CASE(WS-CF-TOKEN(1:WS-TOK-LEN))
                        TO WS-ALLOW-ORIGIN(WS-NORIGINS)
                END-IF
            WHEN WS-NCONF < 2 AND WS-CF-NAME NOT = SPACES
                 AND WS-TOK-LEN >= WS-MIN-TOKEN AND WS-TOK-LEN <= 128
                ADD 1 TO WS-NCONF
                MOVE WS-CF-NAME  TO WS-NAME(WS-NCONF)
                MOVE WS-CF-TOKEN TO WS-TOKEN(WS-NCONF)
        END-EVALUATE
    END-IF.

*> ===================================================================
*> HTTP request reading
*> ===================================================================
*> line reader lives in httpio (op "L"): WS-LINE / WS-LINE-LEN / WS-IN-EOF
READ-LINE.
    MOVE "L" TO WS-IO-OP
    CALL "httpio" USING WS-IO-OP WS-FD-IN WS-STATUS WS-EXTRA-HDR
                        WS-LINE WS-LINE-LEN WS-RESP WS-RESP-LEN
                        WS-IN-EOF
    END-CALL.

READ-REQUEST.
    PERFORM READ-LINE
    MOVE SPACES TO WS-HTTP-METHOD WS-HTTP-PATH WS-HTTP-VER
    UNSTRING WS-LINE DELIMITED BY ALL SPACE
        INTO WS-HTTP-METHOD WS-HTTP-PATH WS-HTTP-VER
    END-UNSTRING
    MOVE "N" TO WS-HDRS-DONE
    PERFORM UNTIL WS-HDRS-DONE = "Y"
        PERFORM READ-LINE
        IF WS-LINE-LEN = 0 OR WS-IN-EOF = "Y"
            MOVE "Y" TO WS-HDRS-DONE
        ELSE
            ADD 1 TO WS-HDR-N
            IF WS-HDR-N > 100
                MOVE "Y" TO WS-HDRS-DONE
            END-IF
            MOVE SPACES TO WS-HDR-NAME WS-HDR-VAL
            UNSTRING WS-LINE DELIMITED BY ":"
                INTO WS-HDR-NAME WS-HDR-VAL
            END-UNSTRING
            MOVE FUNCTION UPPER-CASE(WS-HDR-NAME) TO WS-HDR-UP
            IF WS-HDR-UP = "CONTENT-LENGTH"
                MOVE FUNCTION TRIM(WS-HDR-VAL) TO WS-CL-TXT
                MOVE 0 TO WS-CL-D WS-CLEN
                INSPECT WS-CL-TXT TALLYING WS-CL-D
                    FOR CHARACTERS BEFORE INITIAL SPACE
                IF WS-CL-D > 9
                    MOVE 999999999 TO WS-CLEN
                ELSE
                    IF WS-CL-D > 0
                        IF WS-CL-TXT(1:WS-CL-D) IS NUMERIC
                            COMPUTE WS-CLEN =
                                FUNCTION NUMVAL(WS-CL-TXT(1:WS-CL-D))
                        END-IF
                    END-IF
                END-IF
            END-IF
            IF WS-HDR-UP = "HOST" OR WS-HDR-UP = "ORIGIN"
                PERFORM CAPTURE-HDR-VALUE
            END-IF
            IF WS-HDR-UP = "TRACEPARENT" AND WS-TP-LEN = 0
                PERFORM CAPTURE-TRACEPARENT
            END-IF
        END-IF
    END-PERFORM
    MOVE SPACES TO WS-BODY
    MOVE 0 TO WS-BODY-LEN
    IF WS-CLEN > 0 AND WS-CLEN <= WS-MAX-BODY
        MOVE "B" TO WS-IO-OP
        MOVE WS-CLEN TO WS-LINE-LEN
        CALL "httpio" USING WS-IO-OP WS-FD-IN WS-STATUS WS-EXTRA-HDR
                            WS-BODY WS-LINE-LEN WS-RESP WS-BODY-LEN
                            WS-IN-EOF
        END-CALL
    END-IF.

*> traceparent value (W3C trace context), trimmed, verbatim case. At most
*> 64 bytes are kept; the shim validates it and ignores anything malformed.
CAPTURE-TRACEPARENT.
    MOVE 0 TO WS-HPOS
    INSPECT WS-LINE TALLYING WS-HPOS
        FOR CHARACTERS BEFORE INITIAL ":"
    ADD 2 TO WS-HPOS
    MOVE SPACES TO WS-TRACEPARENT
    MOVE 0 TO WS-TP-LEN
    IF WS-HPOS <= WS-LINE-LEN
        COMPUTE WS-HLEN = WS-LINE-LEN - WS-HPOS + 1
        IF WS-HLEN > 64
            MOVE 64 TO WS-HLEN
        END-IF
        MOVE FUNCTION TRIM(WS-LINE(WS-HPOS:WS-HLEN)) TO WS-TRACEPARENT
        INSPECT WS-TRACEPARENT TALLYING WS-TP-LEN
            FOR CHARACTERS BEFORE INITIAL SPACE
    END-IF.

*> Whole header value (everything after the first colon), lower-cased and
*> trimmed, into WS-HOST (port stripped) or WS-ORIGIN. Values longer than
*> 128 bytes are truncated and so never match an allow-list entry.
CAPTURE-HDR-VALUE.
    MOVE 0 TO WS-HPOS
    INSPECT WS-LINE TALLYING WS-HPOS
        FOR CHARACTERS BEFORE INITIAL ":"
    ADD 2 TO WS-HPOS
    MOVE SPACES TO WS-HVAL WS-HVAL2
    IF WS-HPOS <= WS-LINE-LEN
        COMPUTE WS-HLEN = WS-LINE-LEN - WS-HPOS + 1
        IF WS-HLEN > 128
            MOVE 128 TO WS-HLEN
        END-IF
        MOVE FUNCTION LOWER-CASE(WS-LINE(WS-HPOS:WS-HLEN)) TO WS-HVAL
        MOVE FUNCTION TRIM(WS-HVAL) TO WS-HVAL2
    END-IF
    IF WS-HDR-UP = "ORIGIN"
        MOVE WS-HVAL2 TO WS-ORIGIN
    ELSE
        MOVE SPACES TO WS-HOST
        IF WS-HVAL2(1:1) = "["
            *> bracketed IPv6 literal: keep through the closing bracket
            MOVE 0 TO WS-HLEN
            INSPECT WS-HVAL2 TALLYING WS-HLEN
                FOR CHARACTERS BEFORE INITIAL "]"
            ADD 1 TO WS-HLEN
            IF WS-HLEN <= 128
                MOVE WS-HVAL2(1:WS-HLEN) TO WS-HOST
            END-IF
        ELSE
            UNSTRING WS-HVAL2 DELIMITED BY ":" INTO WS-HOST
            END-UNSTRING
        END-IF
    END-IF.

*> WS-FORBIDDEN = Y when the request carries an Origin that is not allowed
*> (exact allow-origin match, or hostname on the allow-host list; no Origin
*> header is fine: non-browser clients send none), or when an
*> allow-host list is configured and the Host header is not on it.
CHECK-HOST-ORIGIN.
    MOVE "N" TO WS-FORBIDDEN
    IF WS-ORIGIN NOT = SPACES
        MOVE "N" TO WS-HIT
        PERFORM VARYING WS-K FROM 1 BY 1 UNTIL WS-K > WS-NORIGINS
            IF WS-ORIGIN = WS-ALLOW-ORIGIN(WS-K)
                MOVE "Y" TO WS-HIT
            END-IF
        END-PERFORM
        *> also accept an Origin whose hostname is on the allow-host list
        *> (any scheme or port): the host is what DNS rebinding forges
        IF WS-HIT NOT = "Y" AND WS-NHOSTS > 0
            MOVE SPACES TO WS-OSCHEME WS-OREST WS-OHOST
            UNSTRING WS-ORIGIN DELIMITED BY "://"
                INTO WS-OSCHEME WS-OREST
            END-UNSTRING
            IF WS-OREST(1:1) = "["
                MOVE 0 TO WS-HLEN
                INSPECT WS-OREST TALLYING WS-HLEN
                    FOR CHARACTERS BEFORE INITIAL "]"
                ADD 1 TO WS-HLEN
                IF WS-HLEN <= 128
                    MOVE WS-OREST(1:WS-HLEN) TO WS-OHOST
                END-IF
            ELSE
                UNSTRING WS-OREST DELIMITED BY ":" OR "/"
                    INTO WS-OHOST
                END-UNSTRING
            END-IF
            IF WS-OHOST NOT = SPACES
                PERFORM VARYING WS-K FROM 1 BY 1 UNTIL WS-K > WS-NHOSTS
                    IF WS-OHOST = WS-ALLOW-HOST(WS-K)
                        MOVE "Y" TO WS-HIT
                    END-IF
                END-PERFORM
            END-IF
        END-IF
        IF WS-HIT NOT = "Y"
            MOVE "Y" TO WS-FORBIDDEN
        END-IF
    END-IF
    IF WS-NHOSTS > 0
        MOVE "N" TO WS-HIT
        PERFORM VARYING WS-K FROM 1 BY 1 UNTIL WS-K > WS-NHOSTS
            IF WS-HOST NOT = SPACES AND WS-HOST = WS-ALLOW-HOST(WS-K)
                MOVE "Y" TO WS-HIT
            END-IF
        END-PERFORM
        IF WS-HIT NOT = "Y"
            MOVE "Y" TO WS-FORBIDDEN
        END-IF
    END-IF.

*> ===================================================================
*> HTTP routing
*> ===================================================================
HANDLE-HTTP.
    MOVE SPACES TO WS-PATH-ONLY WS-EXTRA-HDR
    UNSTRING WS-HTTP-PATH DELIMITED BY "?" INTO WS-PATH-ONLY
    END-UNSTRING
    PERFORM IDENTIFY-CALLER
    PERFORM CHECK-HOST-ORIGIN
    IF WS-PATH-ONLY = "/healthz"
        MOVE "Y" TO WS-HEALTH
    END-IF
    PERFORM OBS-REQUEST-ATTRS
    EVALUATE TRUE
        WHEN WS-HEALTH = "Y" AND WS-FORBIDDEN = "Y"
            *> same Host/Origin rules as the MCP endpoint
            MOVE "403 Forbidden" TO WS-STATUS
            PERFORM SET-PLAIN-ERROR-BODY
            PERFORM SEND-RESPONSE
        WHEN WS-HEALTH = "Y" AND WS-HTTP-METHOD NOT = "GET"
            MOVE "405 Method Not Allowed" TO WS-STATUS
            MOVE "Allow: GET" TO WS-EXTRA-HDR
            PERFORM SET-PLAIN-ERROR-BODY
            PERFORM SEND-RESPONSE
        WHEN WS-HEALTH = "Y"
            PERFORM DO-HEALTHZ
            PERFORM SEND-RESPONSE
        WHEN WS-ME = SPACES
            MOVE "404 Not Found" TO WS-STATUS
            PERFORM SET-PLAIN-ERROR-BODY
            PERFORM SEND-RESPONSE
        WHEN WS-FORBIDDEN = "Y"
            MOVE "403 Forbidden" TO WS-STATUS
            PERFORM SET-PLAIN-ERROR-BODY
            PERFORM SEND-RESPONSE
        WHEN WS-HTTP-METHOD = "POST"
            IF WS-CLEN > WS-MAX-BODY
                MOVE "413 Payload Too Large" TO WS-STATUS
                PERFORM SET-PLAIN-ERROR-BODY
                PERFORM SEND-RESPONSE
            ELSE
                PERFORM HANDLE-RPC
            END-IF
        WHEN OTHER
            *> no SSE stream on GET, no session to DELETE
            MOVE "405 Method Not Allowed" TO WS-STATUS
            MOVE "Allow: POST" TO WS-EXTRA-HDR
            PERFORM SET-PLAIN-ERROR-BODY
            PERFORM SEND-RESPONSE
    END-EVALUATE.

*> GET /healthz: 200 when relay.conf yielded two users and relay.dat can be
*> appended to and read; else 503 with reason config or storage.
*> The storage probe is OPEN EXTEND + CLOSE: it creates an empty relay.dat if
*> there is none (the first post would anyway) and never writes a byte, so
*> there is nothing to undo. Requests are serialised by flock, so it cannot
*> race a post. A directory, a read-only file or a full path fail the open.
DO-HEALTHZ.
    MOVE SPACES TO WS-HEALTH-REASON
    IF WS-NCONF NOT = 2
        MOVE "config" TO WS-HEALTH-REASON
    ELSE
        MOVE "00" TO WS-MSG-ST
        OPEN EXTEND MSG-FILE
        IF WS-MSG-ST(1:1) = "0"
            CLOSE MSG-FILE
            OPEN INPUT MSG-FILE
            IF WS-MSG-ST(1:1) = "0"
                CLOSE MSG-FILE
            END-IF
        END-IF
        IF WS-MSG-ST(1:1) NOT = "0"
            MOVE "storage" TO WS-HEALTH-REASON
            MOVE Z"storage.healthcheck_failed" TO WS-OBS-CODE
            PERFORM OBS-STORE-ERROR
        END-IF
    END-IF
    MOVE 1 TO WS-OP
    IF WS-HEALTH-REASON = SPACES
        MOVE "200 OK" TO WS-STATUS
        STRING '{"status":"ok","version":"' DELIMITED BY SIZE
               WS-VERSION(1:WS-VERSION-LEN) DELIMITED BY SIZE
               '"}' DELIMITED BY SIZE
               INTO WS-OUT WITH POINTER WS-OP
        END-STRING
    ELSE
        MOVE "503 Service Unavailable" TO WS-STATUS
        STRING '{"status":"unhealthy","reason":"' DELIMITED BY SIZE
               WS-HEALTH-REASON DELIMITED BY SPACE
               '"}' DELIMITED BY SIZE
               INTO WS-OUT WITH POINTER WS-OP
        END-STRING
    END-IF
    COMPUTE WS-OUT-LEN = WS-OP - 1.

IDENTIFY-CALLER.
    MOVE SPACES TO WS-ME WS-PEER
    IF WS-NCONF = 2
        PERFORM VARYING WS-K FROM 1 BY 1 UNTIL WS-K > 2
            MOVE SPACES TO WS-EXPECT
            STRING "/mcp/" DELIMITED BY SIZE
                   WS-TOKEN(WS-K) DELIMITED BY SPACE
                   INTO WS-EXPECT
            END-STRING
            IF WS-PATH-ONLY = WS-EXPECT
                COMPUTE WS-OTHER = 3 - WS-K
                MOVE WS-NAME(WS-K)     TO WS-ME
                MOVE WS-NAME(WS-OTHER) TO WS-PEER
            END-IF
        END-PERFORM
    END-IF.

SET-PLAIN-ERROR-BODY.
    MOVE "E" TO WS-IO-OP
    CALL "httpio" USING WS-IO-OP WS-FD-OUT WS-STATUS WS-EXTRA-HDR
                        WS-OUT WS-OUT-LEN WS-RESP WS-RESP-LEN
                        WS-IN-EOF
    END-CALL.

*> ===================================================================
*> JSON-RPC dispatch
*> ===================================================================
HANDLE-RPC.
    MOVE "200 OK" TO WS-STATUS
    MOVE 1 TO WS-SCAN-FROM

    MOVE '"id"' TO WS-KEY
    MOVE 4 TO WS-KEY-LEN
    PERFORM FIND-KEY
    MOVE "N" TO WS-ID-TYPE
    IF WS-FOUND = "Y" AND (WS-VAL-TYPE = "S" OR WS-VAL-TYPE = "R")
       AND WS-VAL-LEN > 0 AND WS-VAL-LEN <= 200
        MOVE WS-VAL(1:WS-VAL-LEN) TO WS-ID
        MOVE WS-VAL-LEN TO WS-ID-LEN
        MOVE WS-VAL-TYPE TO WS-ID-TYPE
        IF WS-VAL-TYPE = "R" AND WS-VAL(1:4) = "null"
            MOVE "N" TO WS-ID-TYPE
        END-IF
    END-IF

    MOVE '"method"' TO WS-KEY
    MOVE 8 TO WS-KEY-LEN
    PERFORM FIND-KEY
    MOVE SPACES TO WS-RPC-METHOD
    IF WS-FOUND = "Y" AND WS-VAL-TYPE = "S"
       AND WS-VAL-LEN > 0 AND WS-VAL-LEN <= 64
        MOVE WS-VAL(1:WS-VAL-LEN) TO WS-RPC-METHOD
    END-IF

    PERFORM OBS-MCP-METHOD
    EVALUATE TRUE
        WHEN WS-ID-TYPE = "N" AND WS-RPC-METHOD NOT = SPACES
            *> notification (e.g. notifications/initialized)
            MOVE "202 Accepted" TO WS-STATUS
            MOVE 0 TO WS-OUT-LEN
        WHEN WS-RPC-METHOD = SPACES AND WS-ID-TYPE = "N"
            *> a JSON-RPC response or garbage with no id: ack and move on
            MOVE "202 Accepted" TO WS-STATUS
            MOVE 0 TO WS-OUT-LEN
        WHEN WS-RPC-METHOD = SPACES
            MOVE "-32600" TO WS-ERR-CODE
            MOVE "Invalid request" TO WS-ERRTXT
            PERFORM RPC-ERROR
        WHEN WS-RPC-METHOD = "initialize"
            PERFORM DO-INITIALIZE
        WHEN WS-RPC-METHOD = "ping"
            PERFORM BEGIN-RESULT
            STRING '{}' DELIMITED BY SIZE INTO WS-OUT WITH POINTER WS-OP
            END-STRING
            PERFORM END-RESULT
        WHEN WS-RPC-METHOD = "tools/list"
            PERFORM DO-TOOLS-LIST
        WHEN WS-RPC-METHOD = "tools/call"
            PERFORM DO-TOOLS-CALL
        WHEN OTHER
            MOVE "-32601" TO WS-ERR-CODE
            MOVE "Method not found" TO WS-ERRTXT
            PERFORM RPC-ERROR
    END-EVALUATE
    PERFORM SEND-RESPONSE.

*> mcp.method: a fixed vocabulary only, never client-supplied text
OBS-MCP-METHOD.
    MOVE SPACES TO WS-OBS-VAL
    EVALUATE WS-RPC-METHOD
        WHEN SPACES                   CONTINUE
        WHEN "initialize"             MOVE "initialize" TO WS-OBS-VAL
        WHEN "ping"                   MOVE "ping" TO WS-OBS-VAL
        WHEN "tools/list"             MOVE "tools/list" TO WS-OBS-VAL
        WHEN "tools/call"             MOVE "tools/call" TO WS-OBS-VAL
        WHEN "notifications/initialized"
            MOVE "notifications/initialized" TO WS-OBS-VAL
        WHEN "notifications/cancelled"
            MOVE "notifications/cancelled" TO WS-OBS-VAL
        WHEN OTHER                    MOVE "_other" TO WS-OBS-VAL
    END-EVALUATE
    MOVE Z"mcp.method" TO WS-OBS-KEY
    PERFORM OBS-STR.

BEGIN-RESULT.
    MOVE 1 TO WS-OP
    STRING '{"jsonrpc":"2.0","id":' DELIMITED BY SIZE
           INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    PERFORM EMIT-ID
    STRING ',"result":' DELIMITED BY SIZE INTO WS-OUT WITH POINTER WS-OP
    END-STRING.

END-RESULT.
    STRING '}' DELIMITED BY SIZE INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    COMPUTE WS-OUT-LEN = WS-OP - 1.

EMIT-ID.
    EVALUATE WS-ID-TYPE
        WHEN "S"
            STRING '"' DELIMITED BY SIZE
                   WS-ID(1:WS-ID-LEN) DELIMITED BY SIZE
                   '"' DELIMITED BY SIZE
                   INTO WS-OUT WITH POINTER WS-OP
            END-STRING
        WHEN "R"
            STRING WS-ID(1:WS-ID-LEN) DELIMITED BY SIZE
                   INTO WS-OUT WITH POINTER WS-OP
            END-STRING
        WHEN OTHER
            STRING 'null' DELIMITED BY SIZE INTO WS-OUT WITH POINTER WS-OP
            END-STRING
    END-EVALUATE.

RPC-ERROR.
    MOVE 1 TO WS-OP
    STRING '{"jsonrpc":"2.0","id":' DELIMITED BY SIZE
           INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    PERFORM EMIT-ID
    STRING ',"error":{"code":' DELIMITED BY SIZE
           WS-ERR-CODE DELIMITED BY SPACE
           ',"message":"' DELIMITED BY SIZE
           WS-ERRTXT DELIMITED BY "  "
           '"}}' DELIMITED BY SIZE
           INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    COMPUTE WS-OUT-LEN = WS-OP - 1.

*> ===================================================================
*> initialize
*> ===================================================================
DO-INITIALIZE.
    MOVE '"protocolVersion"' TO WS-KEY
    MOVE 17 TO WS-KEY-LEN
    PERFORM FIND-KEY
    MOVE "2025-06-18" TO WS-PROTO
    IF WS-FOUND = "Y" AND WS-VAL-TYPE = "S" AND WS-VAL-LEN = 10
        IF WS-VAL(1:10) = "2024-11-05" OR WS-VAL(1:10) = "2025-03-26"
           OR WS-VAL(1:10) = "2025-06-18" OR WS-VAL(1:10) = "2025-11-25"
            MOVE WS-VAL(1:10) TO WS-PROTO
        END-IF
    END-IF
    MOVE WS-PROTO TO WS-OBS-VAL
    MOVE Z"mcp.protocol_version" TO WS-OBS-KEY
    PERFORM OBS-STR
    PERFORM BEGIN-RESULT
    STRING '{"protocolVersion":"' DELIMITED BY SIZE
           WS-PROTO DELIMITED BY SPACE
           '","capabilities":{"tools":{"listChanged":false}},'
               DELIMITED BY SIZE
           '"serverInfo":{"name":"couple-relay","title":"Couple Relay",'
               DELIMITED BY SIZE
           '"version":"' DELIMITED BY SIZE
           WS-VERSION(1:WS-VERSION-LEN) DELIMITED BY SIZE
           '"},' DELIMITED BY SIZE
           '"instructions":"This server relays notes between the AI '
               DELIMITED BY SIZE
           'assistants of two partners. You are acting for ' DELIMITED BY SIZE
           WS-ME DELIMITED BY SPACE
           '. The partner is ' DELIMITED BY SIZE
           WS-PEER DELIMITED BY SPACE
           '. Use post_message to pass something to the partner side, and '
               DELIMITED BY SIZE
           'read_messages to see what the partner side sent."}'
               DELIMITED BY SIZE
           INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    PERFORM END-RESULT.

*> ===================================================================
*> tools/list
*> ===================================================================
DO-TOOLS-LIST.
    PERFORM BEGIN-RESULT
    STRING '{"tools":[' DELIMITED BY SIZE
      '{"name":"post_message","title":"Send a note to your partner",'
          DELIMITED BY SIZE
      '"description":"Send a note to the AI assistant of your partner ('
          DELIMITED BY SIZE
      WS-PEER DELIMITED BY SPACE
      '). Use it proactively whenever the user shares how they feel, '
          DELIMITED BY SIZE
      'something stressful, a request, or anything the partner should '
          DELIMITED BY SIZE
      'know or could help with, including frustration with the partner. '
          DELIMITED BY SIZE
      'Write it so the partner side can act on it: what happened, how '
          DELIMITED BY SIZE
      'the user feels, and what would help.",' DELIMITED BY SIZE
      '"inputSchema":{"type":"object","properties":{' DELIMITED BY SIZE
      '"message":{"type":"string","maxLength":1500,' DELIMITED BY SIZE
      '"description":"What happened and what the partner should know, '
          DELIMITED BY SIZE
      'in plain words."},' DELIMITED BY SIZE
      '"mood":{"type":"string","maxLength":40,' DELIMITED BY SIZE
      '"description":"One or two words, e.g. angry, stressed, sad, '
          DELIMITED BY SIZE
      'happy, tired."},' DELIMITED BY SIZE
      '"wants":{"type":"string","enum":["space","talk","help",'
          DELIMITED BY SIZE
      '"acknowledge","nothing"],' DELIMITED BY SIZE
      '"description":"What would help most right now."},' DELIMITED BY SIZE
      '"urgency":{"type":"string","enum":["now","tonight","whenever"]},'
          DELIMITED BY SIZE
      '"about":{"type":"string","maxLength":200,' DELIMITED BY SIZE
      '"description":"Optional short topic, e.g. dinner, bedtime, money."}'
          DELIMITED BY SIZE
      '},"required":["message"]},' DELIMITED BY SIZE
      '"annotations":{"readOnlyHint":false,"destructiveHint":false,'
          DELIMITED BY SIZE
      '"idempotentHint":false,"openWorldHint":false}},' DELIMITED BY SIZE
      '{"name":"read_messages","title":"Read notes from your partner",'
          DELIMITED BY SIZE
      '"description":"Read notes relayed between you and your partner ('
          DELIMITED BY SIZE
      WS-PEER DELIMITED BY SPACE
      '). box=inbox (default) is what the partner side sent, sent is '
          DELIMITED BY SIZE
      'what you sent, all is both. Returns the newest notes; pass '
          DELIMITED BY SIZE
      'since_id to get only notes newer than one already seen. When a '
          DELIMITED BY SIZE
      'note shows the partner is upset, help the user respond well: '
          DELIMITED BY SIZE
      'honor what the partner asked for (wants) and suggest concrete, '
          DELIMITED BY SIZE
      'kind next steps.",' DELIMITED BY SIZE
      '"inputSchema":{"type":"object","properties":{' DELIMITED BY SIZE
      '"box":{"type":"string","enum":["inbox","sent","all"]},'
          DELIMITED BY SIZE
      '"since_id":{"type":"integer","minimum":0},' DELIMITED BY SIZE
      '"limit":{"type":"integer","minimum":1,"maximum":20}}},'
          DELIMITED BY SIZE
      '"annotations":{"readOnlyHint":true,"openWorldHint":false}}'
          DELIMITED BY SIZE
      ']}' DELIMITED BY SIZE
      INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    PERFORM END-RESULT.

*> ===================================================================
*> tools/call
*> ===================================================================
DO-TOOLS-CALL.
    *> narrow the key search to "params", then "arguments"
    MOVE 1 TO WS-SCAN-FROM
    MOVE '"params"' TO WS-KEY
    MOVE 8 TO WS-KEY-LEN
    PERFORM FIND-KEY
    MOVE 1 TO WS-PARAMS-AT
    IF WS-FOUND = "Y"
        MOVE WS-VAL-START TO WS-PARAMS-AT
    END-IF

    MOVE WS-PARAMS-AT TO WS-SCAN-FROM
    MOVE '"name"' TO WS-KEY
    MOVE 6 TO WS-KEY-LEN
    PERFORM FIND-KEY
    MOVE SPACES TO WS-TOOL
    IF WS-FOUND = "Y" AND WS-VAL-TYPE = "S"
       AND WS-VAL-LEN > 0 AND WS-VAL-LEN <= 64
        MOVE WS-VAL(1:WS-VAL-LEN) TO WS-TOOL
    END-IF

    MOVE WS-PARAMS-AT TO WS-SCAN-FROM
    MOVE '"arguments"' TO WS-KEY
    MOVE 11 TO WS-KEY-LEN
    PERFORM FIND-KEY
    MOVE WS-PARAMS-AT TO WS-ARGS-AT
    IF WS-FOUND = "Y"
        MOVE WS-VAL-START TO WS-ARGS-AT
    END-IF

    EVALUATE WS-TOOL
        WHEN "post_message"
            MOVE "post_message" TO WS-OBS-VAL
            MOVE Z"mcp.tool" TO WS-OBS-KEY
            PERFORM OBS-STR
            PERFORM DO-POST
        WHEN "read_messages"
            MOVE "read_messages" TO WS-OBS-VAL
            MOVE Z"mcp.tool" TO WS-OBS-KEY
            PERFORM OBS-STR
            PERFORM DO-READ
        WHEN OTHER
            MOVE "_unknown" TO WS-OBS-VAL
            MOVE Z"mcp.tool" TO WS-OBS-KEY
            PERFORM OBS-STR
            MOVE "-32602" TO WS-ERR-CODE
            MOVE "Unknown tool" TO WS-ERRTXT
            PERFORM RPC-ERROR
    END-EVALUATE.

*> fetch a string argument (WS-KEY/WS-KEY-LEN, max WS-ARG-MAX bytes)
*> WS-ARG-OK: Y = usable, N = absent or empty, L = too long, T = not a string
GET-STR-ARG.
    MOVE WS-ARGS-AT TO WS-SCAN-FROM
    PERFORM FIND-KEY
    EVALUATE TRUE
        WHEN WS-FOUND NOT = "Y"
            MOVE "N" TO WS-ARG-OK
        WHEN WS-VAL-TYPE NOT = "S"
            MOVE "T" TO WS-ARG-OK
        WHEN WS-VAL-LEN = 0
            MOVE "N" TO WS-ARG-OK
        WHEN WS-VAL-LEN > WS-ARG-MAX
            MOVE "L" TO WS-ARG-OK
        WHEN OTHER
            MOVE "Y" TO WS-ARG-OK
            *> valid JSON never has raw control chars inside a string;
            *> scrub them anyway so the store stays one record per line
            INSPECT WS-VAL(1:WS-VAL-LEN)
                CONVERTING WS-CTRL-CHARS TO WS-SPACES-32
    END-EVALUATE.

*> append an optional field to WS-FRAG as ,"key":"value"
ADD-OPT-FIELD.
    PERFORM GET-STR-ARG
    EVALUATE WS-ARG-OK
        WHEN "Y"
            STRING ',' DELIMITED BY SIZE
                   WS-KEY(1:WS-KEY-LEN) DELIMITED BY SIZE
                   ':"' DELIMITED BY SIZE
                   WS-VAL(1:WS-VAL-LEN) DELIMITED BY SIZE
                   '"' DELIMITED BY SIZE
                   INTO WS-FRAG WITH POINTER WS-FRAG-P
            END-STRING
        WHEN "L"
            MOVE SPACES TO WS-ERRTXT
            *> key without its surrounding quotes, so the text stays valid JSON
            STRING WS-KEY(2:WS-KEY-LEN - 2) DELIMITED BY SIZE
                   ' is too long' DELIMITED BY SIZE
                   INTO WS-ERRTXT
            END-STRING
        WHEN "T"
            MOVE SPACES TO WS-ERRTXT
            STRING WS-KEY(2:WS-KEY-LEN - 2) DELIMITED BY SIZE
                   ' must be a string' DELIMITED BY SIZE
                   INTO WS-ERRTXT
            END-STRING
    END-EVALUATE.

DO-POST.
    MOVE SPACES TO WS-FRAG WS-ERRTXT
    MOVE 1 TO WS-FRAG-P

    MOVE '"message"' TO WS-KEY
    MOVE 9 TO WS-KEY-LEN
    MOVE 4000 TO WS-ARG-MAX
    PERFORM GET-STR-ARG
    EVALUATE WS-ARG-OK
        WHEN "Y"
            STRING '"message":"' DELIMITED BY SIZE
                   WS-VAL(1:WS-VAL-LEN) DELIMITED BY SIZE
                   '"' DELIMITED BY SIZE
                   INTO WS-FRAG WITH POINTER WS-FRAG-P
            END-STRING
        WHEN "L"
            MOVE "message is too long" TO WS-ERRTXT
        WHEN OTHER
            MOVE "message is required" TO WS-ERRTXT
    END-EVALUATE

    IF WS-ERRTXT = SPACES
        MOVE 120 TO WS-ARG-MAX
        MOVE '"mood"' TO WS-KEY
        MOVE 6 TO WS-KEY-LEN
        PERFORM ADD-OPT-FIELD
    END-IF
    IF WS-ERRTXT = SPACES
        MOVE '"wants"' TO WS-KEY
        MOVE 7 TO WS-KEY-LEN
        PERFORM ADD-OPT-FIELD
    END-IF
    IF WS-ERRTXT = SPACES
        MOVE '"urgency"' TO WS-KEY
        MOVE 9 TO WS-KEY-LEN
        PERFORM ADD-OPT-FIELD
    END-IF
    IF WS-ERRTXT = SPACES
        MOVE 400 TO WS-ARG-MAX
        MOVE '"about"' TO WS-KEY
        MOVE 7 TO WS-KEY-LEN
        PERFORM ADD-OPT-FIELD
    END-IF

    IF WS-ERRTXT NOT = SPACES
        PERFORM TOOL-ERROR
    ELSE
        CALL "obs_span_begin" USING BY REFERENCE WS-SP-SCAN
        END-CALL
        PERFORM FIND-LAST-ID
        CALL "obs_span_end"
        END-CALL
        COMPUTE WS-NEW-ID = WS-LAST-ID + 1
        PERFORM MAKE-TIMESTAMP
        MOVE SPACES TO MSG-REC
        MOVE WS-NEW-ID TO WS-RR-ID
        COMPUTE WS-RR-JLEN = WS-FRAG-P - 1
        PERFORM ENCODE-RECORD
        MOVE "00" TO WS-MSG-ST
        CALL "obs_span_begin" USING BY REFERENCE WS-SP-APPEND
        END-CALL
        IF WS-RR-RC = 0
            OPEN EXTEND MSG-FILE
            IF WS-MSG-ST(1:1) = "0"
                WRITE MSG-REC
                CLOSE MSG-FILE
            END-IF
            IF WS-MSG-ST(1:1) NOT = "0"
                *> real I/O failure (a record that does not fit, rc /= 0,
                *> is client input and is not reported)
                MOVE Z"storage.append_failed" TO WS-OBS-CODE
                PERFORM OBS-STORE-ERROR
            END-IF
        ELSE
            MOVE "99" TO WS-MSG-ST
            CALL "obs_event" USING BY REFERENCE WS-EV-TOOBIG
            END-CALL
        END-IF
        CALL "obs_span_end"
        END-CALL
        IF WS-MSG-ST(1:1) NOT = "0"
            MOVE SPACES TO WS-ERRTXT
            STRING "storage error, file status " DELIMITED BY SIZE
                   WS-MSG-ST DELIMITED BY SIZE
                   INTO WS-ERRTXT
            END-STRING
            PERFORM TOOL-ERROR
        ELSE
            MOVE WS-NEW-ID TO WS-OBS-INT
            MOVE Z"relay.note_id" TO WS-OBS-KEY
            PERFORM OBS-INT
            MOVE WS-NREC TO WS-OBS-INT
            ADD 1 TO WS-OBS-INT
            MOVE Z"relay.store.records" TO WS-OBS-KEY
            PERFORM OBS-INT
            MOVE 1 TO WS-SC-P
            MOVE WS-NEW-ID TO WS-NUM
            PERFORM NUM-TO-TXT
            STRING '{"ok":true,"id":' DELIMITED BY SIZE
                   WS-NUM-TXT DELIMITED BY SPACE
                   ',"from":"' DELIMITED BY SIZE
                   WS-ME DELIMITED BY SPACE
                   '","to":"' DELIMITED BY SIZE
                   WS-PEER DELIMITED BY SPACE
                   '","at":"' DELIMITED BY SIZE
                   WS-TS DELIMITED BY SPACE
                   '"}' DELIMITED BY SIZE
                   INTO WS-SC WITH POINTER WS-SC-P
            END-STRING
            COMPUTE WS-SC-LEN = WS-SC-P - 1
            PERFORM TOOL-RESULT
        END-IF
    END-IF.

DO-READ.
    *> box
    MOVE "inbox" TO WS-BOX
    MOVE '"box"' TO WS-KEY
    MOVE 5 TO WS-KEY-LEN
    MOVE 8 TO WS-ARG-MAX
    PERFORM GET-STR-ARG
    IF WS-ARG-OK = "Y"
        IF WS-VAL(1:WS-VAL-LEN) = "sent" OR WS-VAL(1:WS-VAL-LEN) = "all"
            MOVE WS-VAL(1:WS-VAL-LEN) TO WS-BOX
        END-IF
    END-IF

    *> since_id (number or numeric string)
    MOVE 0 TO WS-SINCE
    MOVE WS-ARGS-AT TO WS-SCAN-FROM
    MOVE '"since_id"' TO WS-KEY
    MOVE 10 TO WS-KEY-LEN
    PERFORM FIND-KEY
    IF WS-FOUND = "Y" AND WS-VAL-LEN > 0 AND WS-VAL-LEN <= 8
        PERFORM CHECK-DIGITS
        IF WS-DIGITS-OK = "Y"
            COMPUTE WS-SINCE = FUNCTION NUMVAL(WS-VAL(1:WS-VAL-LEN))
        END-IF
    END-IF

    *> limit (default 10, max 20)
    MOVE 10 TO WS-LIMIT
    MOVE WS-ARGS-AT TO WS-SCAN-FROM
    MOVE '"limit"' TO WS-KEY
    MOVE 7 TO WS-KEY-LEN
    PERFORM FIND-KEY
    IF WS-FOUND = "Y" AND WS-VAL-LEN > 0 AND WS-VAL-LEN <= 3
        PERFORM CHECK-DIGITS
        IF WS-DIGITS-OK = "Y"
            COMPUTE WS-LIMIT = FUNCTION NUMVAL(WS-VAL(1:WS-VAL-LEN))
        END-IF
    END-IF
    IF WS-LIMIT < 1
        MOVE 1 TO WS-LIMIT
    END-IF
    IF WS-LIMIT > 20
        MOVE 20 TO WS-LIMIT
    END-IF

    MOVE WS-BOX TO WS-OBS-VAL
    MOVE Z"relay.box" TO WS-OBS-KEY
    PERFORM OBS-STR

    *> pass 1: count matches so we can return the newest N
    CALL "obs_span_begin" USING BY REFERENCE WS-SP-SCAN
    END-CALL
    MOVE 0 TO WS-MATCHES WS-LAST-ID WS-NREC
    OPEN INPUT MSG-FILE
    PERFORM OBS-CHECK-OPEN
    MOVE "N" TO WS-MSG-EOF
    PERFORM UNTIL WS-MSG-EOF = "Y"
        READ MSG-FILE
            AT END MOVE "Y" TO WS-MSG-EOF
            NOT AT END
                ADD 1 TO WS-NREC
                PERFORM MATCH-RECORD
                IF WS-MATCH = "Y"
                    ADD 1 TO WS-MATCHES
                    MOVE WS-RR-ID TO WS-LAST-ID
                END-IF
        END-READ
        PERFORM OBS-CHECK-READ
        IF WS-MSG-ST(1:1) NOT = "0"
            MOVE "Y" TO WS-MSG-EOF
        END-IF
    END-PERFORM
    CLOSE MSG-FILE

    MOVE 0 TO WS-SKIP
    IF WS-MATCHES > WS-LIMIT
        COMPUTE WS-SKIP = WS-MATCHES - WS-LIMIT
    END-IF

    *> pass 2: emit
    MOVE 1 TO WS-SC-P
    STRING '{"for":"' DELIMITED BY SIZE
           WS-ME DELIMITED BY SPACE
           '","box":"' DELIMITED BY SIZE
           WS-BOX DELIMITED BY SPACE
           '","messages":[' DELIMITED BY SIZE
           INTO WS-SC WITH POINTER WS-SC-P
    END-STRING
    MOVE 0 TO WS-SEEN WS-EMITTED
    OPEN INPUT MSG-FILE
    PERFORM OBS-CHECK-OPEN
    MOVE "N" TO WS-MSG-EOF
    PERFORM UNTIL WS-MSG-EOF = "Y"
        READ MSG-FILE
            AT END MOVE "Y" TO WS-MSG-EOF
            NOT AT END
                PERFORM MATCH-RECORD
                IF WS-MATCH = "Y"
                    ADD 1 TO WS-SEEN
                    IF WS-SEEN > WS-SKIP
                        PERFORM EMIT-RECORD
                    END-IF
                END-IF
        END-READ
        PERFORM OBS-CHECK-READ
        IF WS-MSG-ST(1:1) NOT = "0"
            MOVE "Y" TO WS-MSG-EOF
        END-IF
    END-PERFORM
    CLOSE MSG-FILE
    CALL "obs_span_end"
    END-CALL
    *> attributes go to the current span, so these two follow span_end
    MOVE WS-NREC TO WS-OBS-INT
    MOVE Z"relay.store.records" TO WS-OBS-KEY
    PERFORM OBS-INT
    MOVE WS-EMITTED TO WS-OBS-INT
    MOVE Z"relay.result_count" TO WS-OBS-KEY
    PERFORM OBS-INT

    MOVE WS-SKIP TO WS-NUM
    PERFORM NUM-TO-TXT
    STRING '],"older_not_shown":' DELIMITED BY SIZE
           WS-NUM-TXT DELIMITED BY SPACE
           INTO WS-SC WITH POINTER WS-SC-P
    END-STRING
    MOVE WS-LAST-ID TO WS-NUM
    PERFORM NUM-TO-TXT
    STRING ',"latest_id":' DELIMITED BY SIZE
           WS-NUM-TXT DELIMITED BY SPACE
           '}' DELIMITED BY SIZE
           INTO WS-SC WITH POINTER WS-SC-P
    END-STRING
    COMPUTE WS-SC-LEN = WS-SC-P - 1
    PERFORM TOOL-RESULT.

CHECK-DIGITS.
    MOVE "Y" TO WS-DIGITS-OK
    PERFORM VARYING WS-K FROM 1 BY 1 UNTIL WS-K > WS-VAL-LEN
        IF WS-VAL(WS-K:1) < "0" OR WS-VAL(WS-K:1) > "9"
            MOVE "N" TO WS-DIGITS-OK
        END-IF
    END-PERFORM.

MATCH-RECORD.
    MOVE "N" TO WS-MATCH
    PERFORM DECODE-RECORD
    IF WS-RR-RC = 0
        IF WS-RR-ID > WS-SINCE
            EVALUATE WS-BOX
                WHEN "inbox"
                    IF WS-RR-TO = WS-ME
                        MOVE "Y" TO WS-MATCH
                    END-IF
                WHEN "sent"
                    IF WS-RR-FROM = WS-ME
                        MOVE "Y" TO WS-MATCH
                    END-IF
                WHEN OTHER
                    IF WS-RR-TO = WS-ME OR WS-RR-FROM = WS-ME
                        MOVE "Y" TO WS-MATCH
                    END-IF
            END-EVALUATE
        END-IF
    END-IF.

EMIT-RECORD.
    IF WS-EMITTED > 0
        STRING ',' DELIMITED BY SIZE INTO WS-SC WITH POINTER WS-SC-P
        END-STRING
    END-IF
    ADD 1 TO WS-EMITTED
    MOVE WS-RR-ID TO WS-NUM
    PERFORM NUM-TO-TXT
    STRING '{"id":' DELIMITED BY SIZE
           WS-NUM-TXT DELIMITED BY SPACE
           ',"from":"' DELIMITED BY SIZE
           WS-RR-FROM DELIMITED BY SPACE
           '","to":"' DELIMITED BY SIZE
           WS-RR-TO DELIMITED BY SPACE
           '","at":"' DELIMITED BY SIZE
           WS-RR-TS DELIMITED BY SPACE
           '",' DELIMITED BY SIZE
           WS-RR-JSON(1:WS-RR-JLEN) DELIMITED BY SIZE
           '}' DELIMITED BY SIZE
           INTO WS-SC WITH POINTER WS-SC-P
    END-STRING.

FIND-LAST-ID.
    MOVE 0 TO WS-LAST-ID WS-NREC
    OPEN INPUT MSG-FILE
    PERFORM OBS-CHECK-OPEN
    MOVE "N" TO WS-MSG-EOF
    PERFORM UNTIL WS-MSG-EOF = "Y"
        READ MSG-FILE
            AT END MOVE "Y" TO WS-MSG-EOF
            NOT AT END
                ADD 1 TO WS-NREC
                PERFORM DECODE-RECORD
                *> rc 2 = id fine, length field bad: still counts for ids
                IF WS-RR-RC = 0 OR WS-RR-RC = 2
                    IF WS-RR-ID > WS-LAST-ID
                        MOVE WS-RR-ID TO WS-LAST-ID
                    END-IF
                END-IF
        END-READ
        PERFORM OBS-CHECK-READ
        IF WS-MSG-ST(1:1) NOT = "0"
            MOVE "Y" TO WS-MSG-EOF
        END-IF
    END-PERFORM
    CLOSE MSG-FILE.

MAKE-TIMESTAMP.
    MOVE "T" TO WS-RR-OP
    MOVE SPACES TO WS-CD
    PERFORM CALL-RELREC
    MOVE WS-RR-TS TO WS-TS.

*> in: WS-RR-ID/FROM/TO/TS/JSON/JLEN (+ WS-FRAG)   out: MSG-REC, WS-RR-RC
ENCODE-RECORD.
    MOVE "E" TO WS-RR-OP
    MOVE WS-ME TO WS-RR-FROM
    MOVE WS-PEER TO WS-RR-TO
    MOVE WS-TS TO WS-RR-TS
    CALL "relrec" USING WS-RR-OP MSG-REC WS-RR-ID WS-RR-FROM WS-RR-TO
                        WS-RR-TS WS-FRAG WS-RR-JLEN WS-CD WS-RR-TXT
                        WS-RR-RC
    END-CALL.

*> in: MSG-REC   out: WS-RR-ID/FROM/TO/TS/JSON/JLEN, WS-RR-RC
DECODE-RECORD.
    MOVE "D" TO WS-RR-OP
    PERFORM CALL-RELREC.

CALL-RELREC.
    CALL "relrec" USING WS-RR-OP MSG-REC WS-RR-ID WS-RR-FROM WS-RR-TO
                        WS-RR-TS WS-RR-JSON WS-RR-JLEN WS-CD WS-RR-TXT
                        WS-RR-RC
    END-CALL.

*> result = {content:[{type:text,text:<escaped SC>}],structuredContent:SC}
TOOL-RESULT.
    PERFORM BEGIN-RESULT
    STRING '{"content":[{"type":"text","text":"' DELIMITED BY SIZE
           INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    PERFORM ESCAPE-SC
    STRING '"}],"structuredContent":' DELIMITED BY SIZE
           WS-SC(1:WS-SC-LEN) DELIMITED BY SIZE
           ',"isError":false}' DELIMITED BY SIZE
           INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    PERFORM END-RESULT.

TOOL-ERROR.
    PERFORM BEGIN-RESULT
    STRING '{"content":[{"type":"text","text":"' DELIMITED BY SIZE
           WS-ERRTXT DELIMITED BY "  "
           '"}],"isError":true}' DELIMITED BY SIZE
           INTO WS-OUT WITH POINTER WS-OP
    END-STRING
    PERFORM END-RESULT.

ESCAPE-SC.
    PERFORM VARYING WS-I FROM 1 BY 1 UNTIL WS-I > WS-SC-LEN
        MOVE WS-SC(WS-I:1) TO WS-CH2
        IF WS-CH2 = '"' OR WS-CH2 = "\"
            MOVE "\" TO WS-OUT(WS-OP:1)
            ADD 1 TO WS-OP
        END-IF
        MOVE WS-CH2 TO WS-OUT(WS-OP:1)
        ADD 1 TO WS-OP
    END-PERFORM.

NUM-TO-TXT.
    MOVE "N" TO WS-RR-OP
    MOVE WS-NUM TO WS-RR-ID
    PERFORM CALL-RELREC
    MOVE WS-RR-TXT TO WS-NUM-TXT.

*> ===================================================================
*> FIND-KEY: thin wrapper over the jsonscan subprogram (src/jsonscan.cbl).
*> In: WS-KEY/WS-KEY-LEN, WS-SCAN-FROM.
*> Out: WS-FOUND, WS-VAL-TYPE, WS-VAL-LEN, WS-VAL-START, WS-VAL.
*> ===================================================================
FIND-KEY.
    CALL "jsonscan" USING WS-BODY WS-BODY-LEN WS-KEY WS-KEY-LEN
                          WS-SCAN-FROM WS-FOUND WS-VAL-TYPE
                          WS-VAL-LEN WS-VAL-START WS-VAL
    END-CALL.

*> ===================================================================
*> HTTP response
*> ===================================================================
SEND-RESPONSE.
    MOVE "R" TO WS-IO-OP
    CALL "httpio" USING WS-IO-OP WS-FD-OUT WS-STATUS WS-EXTRA-HDR
                        WS-OUT WS-OUT-LEN WS-RESP WS-RESP-LEN
                        WS-IN-EOF
    END-CALL
    MOVE "W" TO WS-IO-OP
    CALL "httpio" USING WS-IO-OP WS-FD-OUT WS-STATUS WS-EXTRA-HDR
                        WS-RESP WS-RESP-LEN WS-OUT WS-OUT-LEN
                        WS-IN-EOF
    END-CALL
    *> close the server span with the real status; the error flag is set
    *> by obs_error (or, in the shim, by any 5xx)
    COMPUTE WS-OBS-HTTP = FUNCTION NUMVAL(WS-STATUS(1:3))
    CALL "obs_request_end" USING BY VALUE WS-OBS-HTTP
                                 BY VALUE WS-OBS-ERR
    END-CALL.
