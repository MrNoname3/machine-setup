#pragma once
#include <array>
#include <chrono>
#include <cstdint>
#include <optional>
#include <vector>

#include "blackBars.hpp"
#include "ledLayout.hpp"
#include "picture.hpp"

/// @brief How the light looks.
struct LightSettings {
  double brightness = 1.0;                       // 0 to 1, of each LED's full light.
  std::array<double, 3U> white{ 1.0, 1.0, 1.0 }; // Red, green and blue, 0 to 1: the wall's and the strip's tint taken back.
  uint32_t maxCurrent = 3000U;                   // What the strip may draw, in mA.
  std::chrono::milliseconds smoothing{ 100 };    // Time constant of a change; 0 follows at once.
};

/// @brief Works out each LED's colour from the screen.
/// @details The mixing is done in linear light, which is also what an LED's duty cycle is.
class LightMixer final {
public:
  LightMixer(const LedLayout& ledLayout, const LightSettings& lightSettings);

  /// @brief Takes the next picture.
  /// @param picture The screen; nothing while it is off, which the light follows.
  /// @param now When it was read.
  /// @return The colour of each LED, from the strip's start.
  [[nodiscard]] std::vector<Rgb> mix(const std::optional<Picture>& picture, Clock::time_point now);

  [[nodiscard]] uint32_t getLedCount() const { return layout.getCount(); }

private:
  using Light = std::array<double, 3U>;

  [[nodiscard]] static Light getMean(const Picture& picture, const Zone& zone);
  [[nodiscard]] std::vector<Rgb> toColors() const;

  LedLayout layout;
  LightSettings settings;
  BlackBars blackBars;
  Bars zoneBars;
  std::vector<Zone> zones;
  std::vector<Light> lights; // 0 to 1 per channel, smoothed.
  std::optional<Clock::time_point> lastMixAt;
};
