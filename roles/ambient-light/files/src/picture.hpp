#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

/// @brief One colour, as the screen or an LED takes it.
struct Rgb {
  uint8_t red = 0U;
  uint8_t green = 0U;
  uint8_t blue = 0U;

  bool operator==(const Rgb&) const = default;
};

/// @brief The screen, shrunk. Row 0 is the top one.
class Picture final {
public:
  static constexpr uint32_t width = 64U;
  static constexpr uint32_t height = 36U;

  [[nodiscard]] Rgb& at(uint32_t column, uint32_t row) { return pixels.at((static_cast<size_t>(row) * width) + column); }
  [[nodiscard]] const Rgb& at(uint32_t column, uint32_t row) const { return pixels.at((static_cast<size_t>(row) * width) + column); }

private:
  std::array<Rgb, static_cast<size_t>(width) * height> pixels{};
};
