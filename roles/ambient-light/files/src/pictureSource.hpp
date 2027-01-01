#pragma once
#include <optional>

#include "picture.hpp"

/// @brief Something that shows a picture.
class PictureSource {
public:
  PictureSource() = default;
  virtual ~PictureSource() = default;
  PictureSource(const PictureSource&) = delete;
  PictureSource& operator=(const PictureSource&) = delete;
  PictureSource(PictureSource&&) = delete;
  PictureSource& operator=(PictureSource&&) = delete;

  /// @brief Reads what is shown now.
  /// @return The picture, or nothing while the screen is off.
  [[nodiscard]] virtual std::optional<Picture> read() = 0;
};
