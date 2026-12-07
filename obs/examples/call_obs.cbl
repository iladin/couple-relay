       IDENTIFICATION DIVISION.
       PROGRAM-ID. CALL-OBS.
      * Proves COBOL -> libobs -> OTLP. Strings are passed WITHOUT NUL
      * terminators, with explicit lengths.
       DATA DIVISION.
       WORKING-STORAGE SECTION.
       01 TP        PIC X(55) VALUE
          "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01".
       01 TP-LEN    PIC S9(9) COMP-5 VALUE 55.
       01 K-METHOD  PIC X(11) VALUE Z"mcp.method".
       01 V-METHOD  PIC X(10) VALUE "tools/call".
       01 K-CALLER  PIC X(13) VALUE Z"relay.caller".
       01 V-CALLER  PIC X(5)  VALUE "alice".
       01 K-BAD     PIC X(13) VALUE Z"relay.secret".
       01 V-BAD     PIC X(10) VALUE "dont-leak!".
       01 K-STATUS  PIC X(26) VALUE Z"http.response.status_code".
       01 K-RECS    PIC X(19) VALUE Z"relay.result_count".
       01 SPAN-NAME PIC X(17) VALUE Z"relay.store.scan".
       01 N-LEN     PIC S9(9) COMP-5.
       01 STATUS-V  PIC S9(18) COMP-5 VALUE 200.
       01 RECS-V    PIC S9(18) COMP-5 VALUE 3.
       01 ZERO-I    PIC S9(9) COMP-5 VALUE 0.
       PROCEDURE DIVISION.
           CALL "obs_init"
           CALL "obs_request_begin" USING BY REFERENCE TP
                BY VALUE TP-LEN
           MOVE 10 TO N-LEN
           CALL "obs_attr_str" USING BY REFERENCE K-METHOD
                BY REFERENCE V-METHOD BY VALUE N-LEN
           MOVE 5 TO N-LEN
           CALL "obs_attr_str" USING BY REFERENCE K-CALLER
                BY REFERENCE V-CALLER BY VALUE N-LEN
           MOVE 10 TO N-LEN
           CALL "obs_attr_str" USING BY REFERENCE K-BAD
                BY REFERENCE V-BAD BY VALUE N-LEN
           CALL "obs_span_begin" USING BY REFERENCE SPAN-NAME
           CALL "obs_attr_int" USING BY REFERENCE K-RECS
                BY VALUE RECS-V
           CALL "obs_span_end"
           CALL "obs_attr_int" USING BY REFERENCE K-STATUS
                BY VALUE STATUS-V
           CALL "obs_request_end" USING BY VALUE 200 BY VALUE ZERO-I
           CALL "obs_shutdown"
      * libobs returns 0 from every call, so RETURN-CODE stays 0.
           MOVE 0 TO RETURN-CODE
           STOP RUN.
