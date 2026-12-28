#pragma once
#include <cstdint>
#include <expected>
#include <filesystem>
#include <istream>
#include <map>
#include <string>
#include <vector>

#include "buttonCode.hpp"
#include "doublePress.hpp"
#include "holdRepeater.hpp"

/// @brief What a button does.
struct KeyAction {
  std::vector<uint16_t> keys; // Pressed in this order, released in reverse.
  HoldRule hold;
  DoubleRule doublePress;
};

/// @brief The buttons of a map file. maps/xbox-one-media.map describes the format.
using RemoteMap = std::map<ButtonCode, KeyAction>;

namespace RemoteMaps {
  /// @brief Reads a map.
  /// @return The buttons, or the first error with its line number.
  [[nodiscard]] std::expected<RemoteMap, std::string> parse(std::istream& input);

  /// @brief Reads a map file.
  /// @return The buttons, or the first error with the file's name.
  [[nodiscard]] std::expected<RemoteMap, std::string> load(const std::filesystem::path& path);
} // namespace RemoteMaps
