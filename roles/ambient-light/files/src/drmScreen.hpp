#pragma once
#include <memory>
#include <optional>

#include "pictureSource.hpp"

/// @brief The screen as the kernel's display driver (DRM) shows it, under any desktop.
/// @details Each read shrinks the displayed framebuffer on the GPU. Needs CAP_SYS_ADMIN: the kernel
/// gives another program's framebuffer to nobody else. With several screens on, the first counts.
class DrmScreen final : public PictureSource {
public:
  DrmScreen();
  ~DrmScreen() override;
  DrmScreen(const DrmScreen&) = delete;
  DrmScreen& operator=(const DrmScreen&) = delete;
  DrmScreen(DrmScreen&&) = delete;
  DrmScreen& operator=(DrmScreen&&) = delete;

  [[nodiscard]] std::optional<Picture> read() override;

private:
  class Card;
  class Shrinker;
  std::unique_ptr<Card> card;
  std::unique_ptr<Shrinker> shrinker;
};
