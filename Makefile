COBOL    ?= gcobol
# Extra compiler flags, e.g. make COBFLAGS="--coverage -O0 -g"
COBFLAGS ?=
# Sources: relay.cbl is the main program, the rest are CALLed subprograms
# (see docs/ARCHITECTURE.md). One gcobol/cobc invocation compiles and
# links all of them, so --coverage yields relay-<name>.gcno/.gcda for
# every .cbl file.
SRC   := src/relay.cbl src/jsonscan.cbl src/record.cbl src/httpio.cbl
SUBS  := src/jsonscan.cbl src/record.cbl src/httpio.cbl

# Unit tests (GoogleTest, see tests/unit/README.md)
CXX         ?= g++
GTEST_DIR   ?= /usr/src/googletest/googletest
UNIT_DIR    := build/unit
UNIT_CXXFLAGS ?= -std=c++17 -O0 -g
UNIT_COV    := $(if $(findstring --coverage,$(COBFLAGS)),--coverage)
UNIT_TESTS  := $(wildcard tests/unit/*_test.cpp)
UNIT_OBJS   := $(patsubst src/%.cbl,$(UNIT_DIR)/%.o,$(SUBS))
UNIT_LIBDIR  = $(dir $(shell $(COBOL) -print-file-name=libgcobol.so))

.PHONY: all gnucobol test unit clean

all: relay

relay: $(SRC)
	$(COBOL) $(COBFLAGS) -o $@ $(SRC)

# Alternative build with GnuCOBOL 3.x
gnucobol: $(SRC)
	cobc -x -fstatic-call $(COBFLAGS) -o relay $(SRC)

test: relay
	tests/run-tests.sh ./relay

# Build the COBOL subprograms as objects (gcobol only) and link them
# into a GoogleTest binary that calls them through the C ABI.
unit: $(UNIT_DIR)/unit_tests
	$(UNIT_DIR)/unit_tests

$(UNIT_DIR)/%.o: src/%.cbl
	@mkdir -p $(UNIT_DIR) && echo '*' > build/.gitignore
	$(COBOL) $(COBFLAGS) -c -o $@ $<

$(UNIT_DIR)/gtest-all.o: $(GTEST_DIR)/src/gtest-all.cc
	@mkdir -p $(UNIT_DIR) && echo '*' > build/.gitignore
	$(CXX) -std=c++17 -O1 -I$(GTEST_DIR) -I$(GTEST_DIR)/include -c -o $@ $<

$(UNIT_DIR)/gtest_main.o: $(GTEST_DIR)/src/gtest_main.cc
	@mkdir -p $(UNIT_DIR) && echo '*' > build/.gitignore
	$(CXX) -std=c++17 -O1 -I$(GTEST_DIR)/include -c -o $@ $<

$(UNIT_DIR)/%_test.o: tests/unit/%_test.cpp tests/unit/cobol_api.hpp
	@mkdir -p $(UNIT_DIR) && echo '*' > build/.gitignore
	$(CXX) $(UNIT_CXXFLAGS) -I$(GTEST_DIR)/include -Itests/unit -c -o $@ $<

$(UNIT_DIR)/unit_tests: $(UNIT_OBJS) $(UNIT_DIR)/gtest-all.o \
		$(UNIT_DIR)/gtest_main.o \
		$(patsubst tests/unit/%.cpp,$(UNIT_DIR)/%.o,$(UNIT_TESTS))
	$(CXX) $(UNIT_COV) -o $@ $^ -L$(UNIT_LIBDIR) -lgcobol -lpthread

clean:
	rm -f relay relay-*.gcno relay-*.gcda
	rm -rf tests/.work build
