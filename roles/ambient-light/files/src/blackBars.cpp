#include "blackBars.hpp"

#include <algorithm>
#include <functional>

namespace {
  // The brightest a bar may be: video noise and limited-range black are a little above zero.
  constexpr uint8_t blackLevel = 12U;
  // The widest bars looked for, a sixth of the screen: 2.4:1 films and 4:3 programmes have an eighth.
  constexpr uint32_t maxRows = Picture::height / 6U;
  constexpr uint32_t maxColumns = Picture::width / 6U;

  bool isBlack(const Rgb& color) { return std::max({ color.red, color.green, color.blue }) <= blackLevel; }

  uint32_t countBlackLines(uint32_t limit, uint32_t length, const std::function<Rgb(uint32_t, uint32_t)>& getPixel) {
    for(uint32_t line = 0U; line < limit; line++) {
      for(uint32_t i = 0U; i < length; i++) {
        if(!isBlack(getPixel(line, i))) { return line; }
      }
    }
    return limit;
  }

  uint32_t combine(uint32_t standing, uint32_t first, uint32_t second) {
    const bool stillStands = std::max(first, second) >= standing;
    return std::max(stillStands ? standing : 0U, std::min(first, second));
  }

  bool isDark(const Picture& picture) {
    return countBlackLines(Picture::height, Picture::width, [&picture](uint32_t row, uint32_t column) -> Rgb { return picture.at(column, row); }) == Picture::height;
  }
} // namespace

Bars BlackBars::onPicture(const Picture& picture, Clock::time_point now) {
  // A black screen says nothing about the film's shape.
  if(isDark(picture)) {
    candidate = current;
    return current;
  }
  const uint32_t top = countBlackLines(maxRows, Picture::width, [&picture](uint32_t row, uint32_t i) -> Rgb { return picture.at(i, row); });
  const uint32_t bottom = countBlackLines(maxRows, Picture::width, [&picture](uint32_t row, uint32_t i) -> Rgb { return picture.at(i, Picture::height - 1U - row); });
  const uint32_t left = countBlackLines(maxColumns, Picture::height, [&picture](uint32_t column, uint32_t i) -> Rgb { return picture.at(column, i); });
  const uint32_t right = countBlackLines(maxColumns, Picture::height, [&picture](uint32_t column, uint32_t i) -> Rgb { return picture.at(Picture::width - 1U - column, i); });
  const Bars seen{ .rows = combine(current.rows, top, bottom), .columns = combine(current.columns, left, right) };
  if(seen != candidate) {
    candidate = seen;
    candidateSince = now;
  }
  if((candidate != current) && ((now - candidateSince) >= settling)) { current = candidate; }
  return current;
}
