COBOL ?= gcobol
SRC   := src/relay.cbl

.PHONY: all gnucobol test clean

all: relay

relay: $(SRC)
	$(COBOL) -o $@ $(SRC)

# Alternative build with GnuCOBOL 3.x
gnucobol: $(SRC)
	cobc -x -fstatic-call -o relay $(SRC)

test: relay
	tests/run-tests.sh ./relay

clean:
	rm -f relay
	rm -rf tests/.work
