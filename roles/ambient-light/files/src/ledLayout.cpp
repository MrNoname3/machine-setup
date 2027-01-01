#include "ledLayout.hpp"

#include <algorithm>

namespace {
  // How deep into the picture a zone reaches.
  constexpr uint32_t sideDepth = Picture::width / 8U;
  constexpr uint32_t topDepth = Picture::height / 6U;

  struct Range {
    uint32_t first;
    uint32_t end;
  };

  // The i-th of `count` equal parts, widened to whole pixels.
  Range getPart(Range whole, uint32_t i, uint32_t count) {
    const uint32_t size = whole.end - whole.first;
    return { .first = whole.first + ((i * size) / count), .end = whole.first + ((((i + 1U) * size) + count - 1U) / count) };
  }

  // A bar's last line can be part film, so the film is taken to start one pixel further in.
  Range getFilm(uint32_t size, uint32_t bar) {
    const uint32_t margin = (bar > 0U) ? (bar + 1U) : 0U;
    return { .first = margin, .end = size - margin };
  }
} // namespace

std::vector<Zone> LedLayout::getZones(const Bars& bars) const {
  const Range columns = getFilm(Picture::width, bars.columns);
  const Range rows = getFilm(Picture::height, bars.rows);
  std::vector<Zone> zones;
  zones.reserve(getCount());
  for(uint32_t i = 0U; i < left; i++) {
    const Range part = getPart(rows, left - 1U - i, left);
    zones.push_back({ .firstColumn = columns.first, .endColumn = columns.first + sideDepth, .firstRow = part.first, .endRow = part.end });
  }
  for(uint32_t i = 0U; i < top; i++) {
    const Range part = getPart(columns, i, top);
    zones.push_back({ .firstColumn = part.first, .endColumn = part.end, .firstRow = rows.first, .endRow = rows.first + topDepth });
  }
  for(uint32_t i = 0U; i < right; i++) {
    const Range part = getPart(rows, i, right);
    zones.push_back({ .firstColumn = columns.end - sideDepth, .endColumn = columns.end, .firstRow = part.first, .endRow = part.end });
  }
  if(startsRight) { std::ranges::reverse(zones); }
  return zones;
}
