COBOL    ?= gcobol
# Extra compiler flags, e.g. make COBFLAGS="--coverage -O0 -g"
COBFLAGS ?=
SRC   := src/relay.cbl src/jsonscan.cbl src/record.cbl src/httpio.cbl

.PHONY: all gnucobol test clean

all: relay

relay: $(SRC)
	$(COBOL) $(COBFLAGS) -o $@ $(SRC)

# Alternative build with GnuCOBOL 3.x
gnucobol: $(SRC)
	cobc -x -fstatic-call $(COBFLAGS) -o relay $(SRC)

test: relay
	tests/run-tests.sh ./relay

clean:
	rm -f relay
	rm -rf tests/.work
