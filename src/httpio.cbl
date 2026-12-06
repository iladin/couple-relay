       >>SOURCE FORMAT IS FREE
*> ===================================================================
*> httpio : HTTP byte I/O and response framing (libc read/write).
*>
*> CALL "httpio" USING op fd status extra buf1 len1 buf2 len2 eof
*>
*>   op "L" read one line from fd into buf1 (capacity 8192, space
*>          padded, CR dropped, LF ends the line); len1 = bytes kept.
*>          eof set to "Y" when read() does not return 1 byte.
*>   op "B" read up to len1 body bytes from fd into buf1 (the buffer
*>          is assumed pre-cleared by the caller); len2 = bytes read.
*>          Stops early (eof = "Y") on a short read. Does nothing if
*>          eof is already "Y".
*>   op "R" build the full HTTP response in buf2 (capacity 320600):
*>          status line, headers (status, optional extra header),
*>          blank line, then buf1(1:len1) as the body. len2 = total.
*>          Content-Length equals len1.
*>   op "E" build the plain error body {"error":"<status>"} in buf1
*>          (capacity 320000); len1 = its length.
*>   op "W" write buf1(1:len1) to fd, looping over partial writes.
*> status is X(40) ("200 OK"), extra is X(100) ("Allow: POST" or spaces).
*> No state survives between calls.
*> ===================================================================
IDENTIFICATION DIVISION.
PROGRAM-ID. httpio.

DATA DIVISION.
WORKING-STORAGE SECTION.
01 WS-N                        PIC S9(18) COMP-5.
01 WS-RC                       PIC S9(18) COMP-5.
01 WS-CH                       PIC X.
01 WS-DONE                     PIC X.
01 WS-I                        PIC S9(9) COMP-5.
01 WS-P                        PIC S9(9) COMP-5.
01 WS-WP                       PIC S9(9) COMP-5.
01 WS-CRLF                     PIC XX VALUE X"0D0A".
01 WS-NUM                      PIC 9(9).
01 WS-NUM-ED                   PIC Z(8)9.
01 WS-NUM-TXT                  PIC X(9).

LINKAGE SECTION.
01 LK-OP                       PIC X.
01 LK-FD                       PIC S9(9) COMP-5.
01 LK-STATUS                   PIC X(40).
01 LK-EXTRA                    PIC X(100).
01 LK-BUF1                     PIC X(320600).
01 LK-LEN1                     PIC S9(9) COMP-5.
01 LK-BUF2                     PIC X(320600).
01 LK-LEN2                     PIC S9(9) COMP-5.
01 LK-EOF                      PIC X.

PROCEDURE DIVISION USING LK-OP LK-FD LK-STATUS LK-EXTRA LK-BUF1
                         LK-LEN1 LK-BUF2 LK-LEN2 LK-EOF.
MAIN-PARA.
    EVALUATE LK-OP
        WHEN "L"
            PERFORM READ-LINE
        WHEN "B"
            PERFORM READ-BODY
        WHEN "R"
            PERFORM BUILD-RESPONSE
        WHEN "E"
            PERFORM BUILD-ERROR-BODY
        WHEN "W"
            PERFORM WRITE-ALL
    END-EVALUATE
    GOBACK.

READ-BYTE.
    MOVE 1 TO WS-N
    CALL "read" USING BY VALUE LK-FD
                      BY REFERENCE WS-CH
                      BY VALUE WS-N
                RETURNING WS-RC
    END-CALL.

READ-LINE.
    MOVE SPACES TO LK-BUF1(1:8192)
    MOVE 0 TO LK-LEN1
    MOVE "N" TO WS-DONE
    PERFORM UNTIL WS-DONE = "Y"
        PERFORM READ-BYTE
        IF WS-RC NOT = 1
            MOVE "Y" TO WS-DONE
            MOVE "Y" TO LK-EOF
        ELSE
            EVALUATE WS-CH
                WHEN X"0A"
                    MOVE "Y" TO WS-DONE
                WHEN X"0D"
                    CONTINUE
                WHEN OTHER
                    IF LK-LEN1 < 8192
                        ADD 1 TO LK-LEN1
                        MOVE WS-CH TO LK-BUF1(LK-LEN1:1)
                    END-IF
            END-EVALUATE
        END-IF
    END-PERFORM.

READ-BODY.
    MOVE 0 TO LK-LEN2
    PERFORM VARYING WS-I FROM 1 BY 1
            UNTIL WS-I > LK-LEN1 OR LK-EOF = "Y"
        PERFORM READ-BYTE
        IF WS-RC = 1
            MOVE WS-CH TO LK-BUF1(WS-I:1)
            MOVE WS-I TO LK-LEN2
        ELSE
            MOVE "Y" TO LK-EOF
        END-IF
    END-PERFORM.

BUILD-ERROR-BODY.
    MOVE 1 TO WS-P
    STRING '{"error":"' DELIMITED BY SIZE
           LK-STATUS DELIMITED BY "  "
           '"}' DELIMITED BY SIZE
           INTO LK-BUF1 WITH POINTER WS-P
    END-STRING
    COMPUTE LK-LEN1 = WS-P - 1.

BUILD-RESPONSE.
    MOVE LK-LEN1 TO WS-NUM
    MOVE WS-NUM TO WS-NUM-ED
    MOVE SPACES TO WS-NUM-TXT
    MOVE FUNCTION TRIM(WS-NUM-ED) TO WS-NUM-TXT
    MOVE 1 TO WS-P
    STRING "HTTP/1.1 " DELIMITED BY SIZE
           LK-STATUS DELIMITED BY "  "
           WS-CRLF DELIMITED BY SIZE
           "Content-Type: application/json" DELIMITED BY SIZE
           WS-CRLF DELIMITED BY SIZE
           "Content-Length: " DELIMITED BY SIZE
           WS-NUM-TXT DELIMITED BY SPACE
           WS-CRLF DELIMITED BY SIZE
           "Cache-Control: no-store" DELIMITED BY SIZE
           WS-CRLF DELIMITED BY SIZE
           "Connection: close" DELIMITED BY SIZE
           WS-CRLF DELIMITED BY SIZE
           INTO LK-BUF2 WITH POINTER WS-P
    END-STRING
    IF LK-EXTRA NOT = SPACES
        STRING LK-EXTRA DELIMITED BY "  "
               WS-CRLF DELIMITED BY SIZE
               INTO LK-BUF2 WITH POINTER WS-P
        END-STRING
    END-IF
    STRING WS-CRLF DELIMITED BY SIZE INTO LK-BUF2 WITH POINTER WS-P
    END-STRING
    IF LK-LEN1 > 0
        STRING LK-BUF1(1:LK-LEN1) DELIMITED BY SIZE
               INTO LK-BUF2 WITH POINTER WS-P
        END-STRING
    END-IF
    COMPUTE LK-LEN2 = WS-P - 1.

WRITE-ALL.
    MOVE 1 TO WS-WP
    PERFORM UNTIL WS-WP > LK-LEN1
        COMPUTE WS-N = LK-LEN1 - WS-WP + 1
        IF WS-N > 4096
            MOVE 4096 TO WS-N
        END-IF
        CALL "write" USING BY VALUE LK-FD
                           BY REFERENCE LK-BUF1(WS-WP:WS-N)
                           BY VALUE WS-N
                     RETURNING WS-RC
        END-CALL
        IF WS-RC <= 0
            COMPUTE WS-WP = LK-LEN1 + 1
        ELSE
            ADD WS-RC TO WS-WP
        END-IF
    END-PERFORM.
