#pragma once
#include <cstdint>
#include <optional>
#include <span>
#include <string_view>

/// @brief A key as linux/input-event-codes.h names it.
struct KeyName {
  std::string_view name;
  uint16_t code = 0U;
};

namespace KeyNames {
  /// @brief Every KEY_ name of the kernel headers the program was built with.
  [[nodiscard]] std::span<const KeyName> getAll();

  /// @brief Looks up the code of a key.
  [[nodiscard]] std::optional<uint16_t> find(std::string_view name);
} // namespace KeyNames
