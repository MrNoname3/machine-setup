# Builds ir-remote with g++ 13 or newer and the kernel headers alone.
#
#   make            the daemon
#   make test       the tests, under the address and undefined-behaviour sanitizers
#   make generated  the sources made by the build
#   make flags      the libraries' compiler flags: none
VPATH := $(dir $(lastword $(MAKEFILE_LIST)))
CXXFLAGS := -std=c++23 -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Werror
SANITIZE := -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
LIBRARY := daemon.cpp keyboard.cpp keyNames.cpp mapStore.cpp remoteMap.cpp
HEADERS := $(notdir $(wildcard $(VPATH)*.hpp))

ir-remote: main.cpp $(LIBRARY) $(HEADERS) keyNames.inc
	$(CXX) $(CXXFLAGS) -O2 -I. -o $@ $(filter %.cpp,$^)

.PHONY: test generated flags
generated: keyNames.inc

flags:
	@echo

test: ir-remote-test
	./ir-remote-test $(VPATH)../maps

ir-remote-test: ../../tests/test.cpp $(LIBRARY) $(HEADERS) keyNames.inc
	$(CXX) $(CXXFLAGS) $(SANITIZE) -g -I. -I$(VPATH). -o $@ $(filter %.cpp,$^)

# Every KEY_ name of the kernel headers, sorted, one KeyName each. In two steps, as a pipe
# would hide a failed compiler.
keyNames.inc: Makefile
	$(CXX) -x c++ -dM -E -include linux/input-event-codes.h -o keyNames.macros /dev/null
	sed -nE '/ KEY_(MAX|RESERVED) /d; s/^#define (KEY_[A-Z0-9_]+) (0x[0-9a-fA-F]+|[0-9]+)$$/{ .name = "\1", .code = \2 },/p' \
	  keyNames.macros | LC_ALL=C sort > $@
