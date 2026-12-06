       >>SOURCE FORMAT IS FREE
*> ===================================================================
*> relrec : relay.dat record codec, timestamp formatter, number->text.
*> (PROGRAM-ID is relrec because RECORD is a reserved word.)
*>
*> CALL "relrec" USING op rec id from to ts json jlen cd txt rc
*>
*> Record layout (4670 bytes, line sequential on disk):
*>   id 9(8) | from X(16) | to X(16) | ts X(25) | jlen 9(5) | json X(4600)
*>
*>   op "E" encode: id from to ts json jlen -> rec
*>        rc 0 ok, 1 jlen outside 0..4600, 2 id outside 0..99999999
*>        (rec is left untouched on rc <> 0)
*>   op "D" decode: rec -> id from to ts jlen json
*>        rc 0 valid (id numeric, jlen numeric and 1..4600; json copied)
*>        rc 1 id not numeric
*>        rc 2 id valid but jlen not numeric or outside 1..4600
*>        (id/from/to/ts/jlen are set whenever they are valid; json
*>        only on rc 0)
*>   op "T" timestamp: cd (CURRENT-DATE layout, 21 bytes; all spaces =
*>        use the clock) -> ts "YYYY-MM-DDThh:mm:ss+hh:mm"
*>   op "N" number to text: id (non-negative) -> txt X(9), left
*>        justified, no leading zeros, space padded
*> Unused arguments are ignored but must still be passed.
*> No state survives between calls.
*> ===================================================================
IDENTIFICATION DIVISION.
PROGRAM-ID. relrec.

DATA DIVISION.
WORKING-STORAGE SECTION.
01 WS-CD                       PIC X(21).
01 WS-NUM                      PIC 9(9).
01 WS-NUM-ED                   PIC Z(8)9.

LINKAGE SECTION.
01 LK-OP                       PIC X.
01 LK-REC.
   05 LK-R-ID                  PIC 9(8).
   05 LK-R-FROM                PIC X(16).
   05 LK-R-TO                  PIC X(16).
   05 LK-R-TS                  PIC X(25).
   05 LK-R-JLEN                PIC 9(5).
   05 LK-R-JSON                PIC X(4600).
01 LK-ID                       PIC S9(9) COMP-5.
01 LK-FROM                     PIC X(16).
01 LK-TO                       PIC X(16).
01 LK-TS                       PIC X(25).
01 LK-JSON                     PIC X(4600).
01 LK-JLEN                     PIC S9(9) COMP-5.
01 LK-CD                       PIC X(21).
01 LK-TXT                      PIC X(9).
01 LK-RC                       PIC S9(9) COMP-5.

PROCEDURE DIVISION USING LK-OP LK-REC LK-ID LK-FROM LK-TO LK-TS
                         LK-JSON LK-JLEN LK-CD LK-TXT LK-RC.
MAIN-PARA.
    MOVE 0 TO LK-RC
    EVALUATE LK-OP
        WHEN "E"
            PERFORM DO-ENCODE
        WHEN "D"
            PERFORM DO-DECODE
        WHEN "T"
            PERFORM DO-TIMESTAMP
        WHEN "N"
            PERFORM DO-NUM
        WHEN OTHER
            MOVE 9 TO LK-RC
    END-EVALUATE
    GOBACK.

DO-ENCODE.
    EVALUATE TRUE
        WHEN LK-JLEN < 0 OR LK-JLEN > 4600
            MOVE 1 TO LK-RC
        WHEN LK-ID < 0 OR LK-ID > 99999999
            MOVE 2 TO LK-RC
        WHEN OTHER
            MOVE SPACES TO LK-REC
            MOVE LK-ID   TO LK-R-ID
            MOVE LK-FROM TO LK-R-FROM
            MOVE LK-TO   TO LK-R-TO
            MOVE LK-TS   TO LK-R-TS
            MOVE LK-JLEN TO LK-R-JLEN
            IF LK-JLEN > 0
                MOVE LK-JSON(1:LK-JLEN) TO LK-R-JSON
            END-IF
    END-EVALUATE.

DO-DECODE.
    IF LK-R-ID IS NOT NUMERIC
        MOVE 1 TO LK-RC
    ELSE
        MOVE LK-R-ID   TO LK-ID
        MOVE LK-R-FROM TO LK-FROM
        MOVE LK-R-TO   TO LK-TO
        MOVE LK-R-TS   TO LK-TS
        IF LK-R-JLEN IS NOT NUMERIC
            MOVE 2 TO LK-RC
            MOVE 0 TO LK-JLEN
        ELSE
            MOVE LK-R-JLEN TO LK-JLEN
            IF LK-JLEN < 1 OR LK-JLEN > 4600
                MOVE 2 TO LK-RC
            ELSE
                MOVE LK-R-JSON TO LK-JSON
            END-IF
        END-IF
    END-IF.

DO-TIMESTAMP.
    *> CURRENT-DATE = YYYYMMDDhhmmsscc+hhmm -> YYYY-MM-DDThh:mm:ss+hh:mm
    IF LK-CD = SPACES
        MOVE FUNCTION CURRENT-DATE TO WS-CD
    ELSE
        MOVE LK-CD TO WS-CD
    END-IF
    MOVE SPACES TO LK-TS
    STRING WS-CD(1:4)  DELIMITED BY SIZE "-" DELIMITED BY SIZE
           WS-CD(5:2)  DELIMITED BY SIZE "-" DELIMITED BY SIZE
           WS-CD(7:2)  DELIMITED BY SIZE "T" DELIMITED BY SIZE
           WS-CD(9:2)  DELIMITED BY SIZE ":" DELIMITED BY SIZE
           WS-CD(11:2) DELIMITED BY SIZE ":" DELIMITED BY SIZE
           WS-CD(13:2) DELIMITED BY SIZE
           WS-CD(17:3) DELIMITED BY SIZE ":" DELIMITED BY SIZE
           WS-CD(20:2) DELIMITED BY SIZE
           INTO LK-TS
    END-STRING.

DO-NUM.
    MOVE LK-ID TO WS-NUM
    MOVE WS-NUM TO WS-NUM-ED
    MOVE SPACES TO LK-TXT
    MOVE FUNCTION TRIM(WS-NUM-ED) TO LK-TXT.
