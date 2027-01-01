#include "lightMixer.hpp"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <ranges>

namespace {
  // A WS2812B's current: each channel at full light, and the chip by itself.
  constexpr double channelCurrent = 20.0;
  constexpr double idleCurrent = 1.0;

  std::array<double, 256U> makeLinearTable() {
    std::array<double, 256U> table{};
    for(size_t i = 0U; i < table.size(); i++) {
      const double value = static_cast<double>(i) / 255.0;
      table.at(i) = (value <= 0.04045) ? (value / 12.92) : std::pow((value + 0.055) / 1.055, 2.4); // sRGB
    }
    return table;
  }
} // namespace

LightMixer::LightMixer(const LedLayout& ledLayout, const LightSettings& lightSettings) :
  layout(ledLayout),
  settings(lightSettings),
  zones(layout.getZones({})),
  lights(zones.size()) {}

std::vector<Rgb> LightMixer::mix(const std::optional<Picture>& picture, Clock::time_point now) {
  double share = 1.0; // How much of the way to the new light is done now.
  if(lastMixAt && (settings.smoothing.count() > 0)) {
    const std::chrono::duration<double, std::milli> elapsed = now - *lastMixAt;
    share = 1.0 - std::exp(-elapsed.count() / static_cast<double>(settings.smoothing.count()));
  }
  lastMixAt = now;
  if(picture) {
    const Bars bars = blackBars.onPicture(*picture, now);
    if(bars != zoneBars) {
      zoneBars = bars;
      zones = layout.getZones(bars);
    }
  }
  for(const auto& [light, zone] : std::views::zip(lights, zones)) {
    const Light target = picture ? getMean(*picture, zone) : Light{};
    for(const auto& [value, goal] : std::views::zip(light, target)) { value += (goal - value) * share; }
  }
  return toColors();
}

LightMixer::Light LightMixer::getMean(const Picture& picture, const Zone& zone) {
  static const std::array<double, 256U> linear = makeLinearTable();
  Light sum{};
  for(uint32_t row = zone.firstRow; row < zone.endRow; row++) {
    for(uint32_t column = zone.firstColumn; column < zone.endColumn; column++) {
      const Rgb& pixel = picture.at(column, row);
      sum[0] += linear.at(pixel.red);
      sum[1] += linear.at(pixel.green);
      sum[2] += linear.at(pixel.blue);
    }
  }
  const double count = static_cast<double>(zone.endRow - zone.firstRow) * static_cast<double>(zone.endColumn - zone.firstColumn);
  for(double& value : sum) { value /= count; }
  return sum;
}

std::vector<Rgb> LightMixer::toColors() const {
  double current = 0.0;
  for(const Light& light : lights) {
    for(const auto& [value, white] : std::views::zip(light, settings.white)) { current += value * white * settings.brightness * channelCurrent; }
  }
  const double allowed = std::max(0.0, static_cast<double>(settings.maxCurrent) - (idleCurrent * static_cast<double>(lights.size())));
  const double scale = settings.brightness * ((current > allowed) ? (allowed / current) : 1.0);
  std::vector<Rgb> colors;
  colors.reserve(lights.size());
  for(const Light& light : lights) {
    std::array<uint8_t, 3U> bytes{};
    for(const auto& [byte, value, white] : std::views::zip(bytes, light, settings.white)) {
      const double level = value * white * scale * 255.0;
      // Rounding up could pass the limit again.
      byte = static_cast<uint8_t>((current > allowed) ? std::floor(level) : std::round(level));
    }
    colors.push_back({ .red = bytes[0], .green = bytes[1], .blue = bytes[2] });
  }
  return colors;
}
