#pragma once
#include <expected>
#include <filesystem>
#include <span>
#include <string>
#include <string_view>

#include "ledLayout.hpp"
#include "lightMixer.hpp"

/// @brief The daemon's command line.
struct Options {
  std::filesystem::path device; // The board's serial port.
  LedLayout layout;
  LightSettings light;

  static constexpr std::string_view usage =
      "usage: ambient-light [OPTION]... DEVICE\n"
      "       ambient-light --screenshot FILE\n"
      "  --left=N --top=N --right=N  LEDs on each edge, as seen by the viewer\n"
      "  --start=left|right          the bottom corner the strip starts in (left)\n"
      "  --brightness=PERCENT        of the LEDs' full light (100)\n"
      "  --white=R,G,B               percent of each channel in white (100,100,100)\n"
      "  --max-current=MA            what the strip may draw (3000)\n"
      "  --smoothing=MS              time constant of a change, 0 for none (100)\n"
      "  --screenshot FILE           write the screen as the daemon sees it, as a PPM\n";

  /// @brief Reads the arguments after the program's name.
  /// @return The options, or what is wrong with the arguments.
  [[nodiscard]] static std::expected<Options, std::string> parse(std::span<char* const> arguments);
};
