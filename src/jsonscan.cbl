       >>SOURCE FORMAT IS FREE
*> ===================================================================
*> jsonscan : minimal JSON key lookup, callable subprogram.
*>
*> CALL "jsonscan" USING body body-len key key-len scan-from
*>                       found val-type val-len val-start val
*>
*> Locates "key": at or after scan-from (1-based) in body(1:body-len)
*> and captures the value that follows. Not a full JSON parser.
*>   found      X  "Y" key found with a ':' after it, else "N"
*>   val-type   X  S string (raw, still JSON-escaped)
*>                 R number/true/false/null raw token
*>                 O object/array (only val-start is reported)
*>                 X malformed / not found
*>   val-len    value length in bytes (string: without the quotes)
*>   val-start  1-based offset of the value (string: the opening quote)
*>   val        value text, space padded; left UNTOUCHED when the value
*>              is empty or longer than 8000 bytes
*> The body buffer must have slack of a few bytes past body-len (the
*> scan may peek one byte beyond); the relay's buffer has 16 spare.
*> All state is local and re-initialized on every call.
*> ===================================================================
IDENTIFICATION DIVISION.
PROGRAM-ID. jsonscan.

DATA DIVISION.
WORKING-STORAGE SECTION.
01 WS-I                        PIC S9(9) COMP-5.
01 WS-J                        PIC S9(9) COMP-5.
01 WS-K                        PIC S9(9) COMP-5.
01 WS-DONE                     PIC X.

LINKAGE SECTION.
01 LK-BODY                     PIC X(16400).
01 LK-BODY-LEN                 PIC S9(9) COMP-5.
01 LK-KEY                      PIC X(32).
01 LK-KEY-LEN                  PIC S9(9) COMP-5.
01 LK-SCAN-FROM                PIC S9(9) COMP-5.
01 LK-FOUND                    PIC X.
01 LK-VAL-TYPE                 PIC X.
01 LK-VAL-LEN                  PIC S9(9) COMP-5.
01 LK-VAL-START                PIC S9(9) COMP-5.
01 LK-VAL                      PIC X(8000).

PROCEDURE DIVISION USING LK-BODY LK-BODY-LEN LK-KEY LK-KEY-LEN
                         LK-SCAN-FROM LK-FOUND LK-VAL-TYPE
                         LK-VAL-LEN LK-VAL-START LK-VAL.
FIND-KEY.
    MOVE "N" TO LK-FOUND
    MOVE 0 TO LK-VAL-LEN LK-VAL-START
    MOVE "X" TO LK-VAL-TYPE
    MOVE LK-SCAN-FROM TO WS-I
    PERFORM UNTIL LK-FOUND = "Y"
                  OR WS-I + LK-KEY-LEN - 1 > LK-BODY-LEN
        IF LK-BODY(WS-I:LK-KEY-LEN) = LK-KEY(1:LK-KEY-LEN)
            MOVE "Y" TO WS-DONE
            IF WS-I > 1
                IF LK-BODY(WS-I - 1:1) = "\"
                    *> an escaped quote inside some string value
                    MOVE "N" TO WS-DONE
                END-IF
            END-IF
            IF WS-DONE = "Y"
                COMPUTE WS-J = WS-I + LK-KEY-LEN
                PERFORM SKIP-WS
                IF LK-BODY(WS-J:1) = ":"
                    ADD 1 TO WS-J
                    PERFORM SKIP-WS
                    PERFORM TAKE-VALUE
                    MOVE "Y" TO LK-FOUND
                END-IF
            END-IF
        END-IF
        ADD 1 TO WS-I
    END-PERFORM
    GOBACK.

SKIP-WS.
    PERFORM UNTIL WS-J > LK-BODY-LEN
                  OR (LK-BODY(WS-J:1) NOT = SPACE
                      AND LK-BODY(WS-J:1) NOT = X"09"
                      AND LK-BODY(WS-J:1) NOT = X"0A"
                      AND LK-BODY(WS-J:1) NOT = X"0D")
        ADD 1 TO WS-J
    END-PERFORM.

TAKE-VALUE.
    MOVE WS-J TO LK-VAL-START
    EVALUATE TRUE
        WHEN WS-J > LK-BODY-LEN
            MOVE "X" TO LK-VAL-TYPE
        WHEN LK-BODY(WS-J:1) = '"'
            ADD 1 TO WS-J
            MOVE WS-J TO WS-K
            MOVE "N" TO WS-DONE
            PERFORM UNTIL WS-DONE = "Y" OR WS-J > LK-BODY-LEN
                EVALUATE LK-BODY(WS-J:1)
                    WHEN "\"
                        ADD 2 TO WS-J
                    WHEN '"'
                        MOVE "Y" TO WS-DONE
                    WHEN OTHER
                        ADD 1 TO WS-J
                END-EVALUATE
            END-PERFORM
            IF WS-DONE = "Y"
                MOVE "S" TO LK-VAL-TYPE
                COMPUTE LK-VAL-LEN = WS-J - WS-K
                IF LK-VAL-LEN > 0 AND LK-VAL-LEN <= 8000
                    MOVE LK-BODY(WS-K:LK-VAL-LEN) TO LK-VAL
                END-IF
            ELSE
                MOVE "X" TO LK-VAL-TYPE
            END-IF
        WHEN LK-BODY(WS-J:1) = "{" OR LK-BODY(WS-J:1) = "["
            MOVE "O" TO LK-VAL-TYPE
        WHEN OTHER
            MOVE WS-J TO WS-K
            PERFORM UNTIL WS-J > LK-BODY-LEN
                          OR LK-BODY(WS-J:1) = ","
                          OR LK-BODY(WS-J:1) = "}"
                          OR LK-BODY(WS-J:1) = "]"
                          OR LK-BODY(WS-J:1) = SPACE
                ADD 1 TO WS-J
            END-PERFORM
            MOVE "R" TO LK-VAL-TYPE
            COMPUTE LK-VAL-LEN = WS-J - WS-K
            IF LK-VAL-LEN > 0 AND LK-VAL-LEN <= 8000
                MOVE LK-BODY(WS-K:LK-VAL-LEN) TO LK-VAL
            END-IF
    END-EVALUATE.
