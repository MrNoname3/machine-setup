# Builds ambient-light with g++ 13 or newer, libdrm, EGL and OpenGL ES.
#
#   make            the daemon
#   make test       the tests, under the address and undefined-behaviour sanitizers
#   make generated  the sources made by the build: none
#   make flags      the libraries' compiler flags
VPATH := $(dir $(lastword $(MAKEFILE_LIST)))
CXXFLAGS := -std=c++23 -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Werror
SANITIZE := -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
# What the tests leave out: they bring a screen of their own.
SCREEN := drmScreen.cpp
LIBRARY := blackBars.cpp daemon.cpp ledLayout.cpp ledProtocol.cpp lightMixer.cpp options.cpp
HEADERS := $(notdir $(wildcard $(VPATH)*.hpp))

ambient-light: main.cpp $(SCREEN) $(LIBRARY) $(HEADERS) Makefile
	$(CXX) $(CXXFLAGS) $(shell pkg-config --cflags libdrm) -O2 -o $@ $(filter %.cpp,$^) $(shell pkg-config --libs libdrm egl glesv2)

.PHONY: test generated flags
generated:

flags:
	@pkg-config --cflags libdrm

test: ambient-light-test
	./ambient-light-test

ambient-light-test: ../../tests/test.cpp $(LIBRARY) $(HEADERS)
	$(CXX) $(CXXFLAGS) $(SANITIZE) -g -I$(VPATH). -o $@ $(filter %.cpp,$^)
