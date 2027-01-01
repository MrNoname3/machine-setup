#include "drmScreen.hpp"

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <fcntl.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <format>
#include <span>
#include <stdexcept>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "uniqueFd.hpp"

namespace {
  template<auto release>
  struct Releaser {
    template<typename T>
    void operator()(T* object) const { release(object); }
  };
  using Resources = std::unique_ptr<drmModeRes, Releaser<drmModeFreeResources>>;
  using Crtc = std::unique_ptr<drmModeCrtc, Releaser<drmModeFreeCrtc>>;
  using FramebufferInfo = std::unique_ptr<drmModeFB2, Releaser<drmModeFreeFB2>>;

  // Each output pixel is the mean of a 4x4 grid of bilinear samples spread over its area.
  constexpr const char* vertexSource = R"(
    attribute vec2 corner;
    varying vec2 place;
    void main() {
      place = corner * 0.5 + 0.5;
      gl_Position = vec4(corner, 0.0, 1.0);
    })";
  constexpr const char* fragmentSource = R"(
    #extension GL_OES_EGL_image_external : require
    precision highp float;
    varying vec2 place;
    uniform samplerExternalOES screen;
    uniform vec2 pixelSize;
    void main() {
      vec3 sum = vec3(0.0);
      for(int y = 0; y < 4; y++) {
        for(int x = 0; x < 4; x++) {
          sum += texture2D(screen, place + (vec2(float(x), float(y)) - 1.5) / 4.0 * pixelSize).rgb;
        }
      }
      gl_FragColor = vec4(sum / 16.0, 1.0);
    })";

  [[noreturn]] void throwErrno(const std::string& what) {
    throw std::system_error(errno, std::generic_category(), what);
  }

  void requireEgl(bool isGood, const char* what) {
    if(!isGood) { throw std::runtime_error(std::format("{} failed: EGL error 0x{:x}", what, static_cast<uint32_t>(::eglGetError()))); }
  }

  template<typename Function>
  Function getFunction(const char* name) {
    const Function function = reinterpret_cast<Function>(::eglGetProcAddress(name));
    if(function == nullptr) { throw std::runtime_error(std::format("the graphics driver has no {}", name)); }
    return function;
  }

  void compileInto(GLuint program, GLenum kind, const char* source) {
    const GLuint shader = ::glCreateShader(kind);
    ::glShaderSource(shader, 1, &source, nullptr);
    ::glCompileShader(shader);
    GLint isCompiled = GL_FALSE;
    ::glGetShaderiv(shader, GL_COMPILE_STATUS, &isCompiled);
    if(isCompiled != GL_TRUE) {
      std::array<char, 1024U> log{};
      ::glGetShaderInfoLog(shader, static_cast<GLsizei>(log.size()), nullptr, log.data());
      throw std::runtime_error(std::format("shader: {}", log.data()));
    }
    ::glAttachShader(program, shader);
    ::glDeleteShader(shader); // It lives on while the program uses it.
  }
} // namespace

/// @brief The display driver's side: which framebuffer is shown.
class DrmScreen::Card final {
public:
  /// @brief A framebuffer, held for as long as this object lives.
  class Framebuffer final {
  public:
    Framebuffer(int cardDescriptor, FramebufferInfo framebufferInfo) :
      card(cardDescriptor),
      info(std::move(framebufferInfo)) {
      if(getHandles()[0] == 0U) { throw std::runtime_error("the kernel does not hand out the screen's framebuffer: CAP_SYS_ADMIN is missing"); }
    }
    // The planes of one buffer share a handle, which is closed once.
    ~Framebuffer() {
      const std::span<const uint32_t> handles = getHandles();
      for(size_t i = 0U; i < handles.size(); i++) {
        const std::span<const uint32_t> earlier = handles.first(i);
        if((handles[i] != 0U) && (std::ranges::find(earlier, handles[i]) == earlier.end())) { ::drmCloseBufferHandle(card, handles[i]); }
      }
    }
    Framebuffer(const Framebuffer&) = delete;
    Framebuffer& operator=(const Framebuffer&) = delete;
    Framebuffer(Framebuffer&&) = delete;
    Framebuffer& operator=(Framebuffer&&) = delete;

    [[nodiscard]] const drmModeFB2& get() const { return *info; }

    /// @brief The framebuffer's memory as a descriptor another driver interface can import.
    [[nodiscard]] UniqueFd exportMemory() const {
      int descriptor = -1;
      if(::drmPrimeHandleToFD(card, getHandles()[0], DRM_CLOEXEC, &descriptor) != 0) { throwErrno("drmPrimeHandleToFD"); }
      return { descriptor, "drmPrimeHandleToFD" };
    }

  private:
    [[nodiscard]] std::span<const uint32_t> getHandles() const { return info->handles; }

    int card;
    FramebufferInfo info;
  };

  Card() :
    device(openFirst()) {}

  /// @brief Takes hold of the framebuffer shown now.
  /// @return Nothing while every screen is off.
  [[nodiscard]] std::unique_ptr<Framebuffer> takeShown() const {
    // The desktop may drop the framebuffer between the two questions; the next one is shown by then.
    for(uint32_t attempt = 0U; attempt < 5U; attempt++) {
      const uint32_t shown = findShown();
      if(shown == 0U) { return nullptr; }
      FramebufferInfo info(::drmModeGetFB2(device.get(), shown));
      if(info) { return std::make_unique<Framebuffer>(device.get(), std::move(info)); }
      if(errno != ENOENT) { throwErrno("drmModeGetFB2"); }
    }
    throw std::runtime_error("the framebuffers change too fast to take hold of one");
  }

private:
  static UniqueFd openFirst() {
    std::vector<std::filesystem::path> nodes;
    for(const std::filesystem::directory_entry& entry : std::filesystem::directory_iterator("/dev/dri")) {
      if(entry.path().filename().string().starts_with("card")) { nodes.push_back(entry.path()); }
    }
    std::ranges::sort(nodes);
    for(const std::filesystem::path& node : nodes) {
      UniqueFd opened(::open(node.c_str(), O_RDWR | O_CLOEXEC), node.string());
      // The first program to open a card becomes its master, and the desktop could not start then.
      ::drmDropMaster(opened.get());
      if(Resources(::drmModeGetResources(opened.get()))) { return opened; }
    }
    throw std::runtime_error("no graphics card with a screen output");
  }

  [[nodiscard]] uint32_t findShown() const {
    const Resources resources(::drmModeGetResources(device.get()));
    if(!resources) { throwErrno("drmModeGetResources"); }
    for(const uint32_t id : std::span(resources->crtcs, static_cast<size_t>(resources->count_crtcs))) {
      const Crtc crtc(::drmModeGetCrtc(device.get(), id));
      if(crtc && (crtc->mode_valid != 0) && (crtc->buffer_id != 0U)) { return crtc->buffer_id; }
    }
    return 0U;
  }

  UniqueFd device;
};

/// @brief The GPU's side: shrinks a framebuffer and reads it back.
class DrmScreen::Shrinker final {
public:
  Shrinker() :
    display(::eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, nullptr, nullptr)) {
    requireEgl((display != EGL_NO_DISPLAY) && (::eglInitialize(display, nullptr, nullptr) == EGL_TRUE), "eglInitialize");
    requireEgl(::eglBindAPI(EGL_OPENGL_ES_API) == EGL_TRUE, "eglBindAPI");
    constexpr std::array<EGLint, 3U> attributes{ EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    context = ::eglCreateContext(display, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, attributes.data());
    requireEgl(context != EGL_NO_CONTEXT, "eglCreateContext");
    requireEgl(::eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context) == EGL_TRUE, "eglMakeCurrent");
    createImage = getFunction<PFNEGLCREATEIMAGEKHRPROC>("eglCreateImageKHR");
    destroyImage = getFunction<PFNEGLDESTROYIMAGEKHRPROC>("eglDestroyImageKHR");
    setTextureImage = getFunction<PFNGLEGLIMAGETARGETTEXTURE2DOESPROC>("glEGLImageTargetTexture2DOES");
    prepareDrawing();
  }

  // Everything made in the context goes with it.
  ~Shrinker() {
    ::eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    ::eglDestroyContext(display, context);
    ::eglTerminate(display);
  }
  Shrinker(const Shrinker&) = delete;
  Shrinker& operator=(const Shrinker&) = delete;
  Shrinker(Shrinker&&) = delete;
  Shrinker& operator=(Shrinker&&) = delete;

  [[nodiscard]] Picture shrink(const Card::Framebuffer& framebuffer) const {
    const EGLImageKHR image = import(framebuffer);
    setTextureImage(GL_TEXTURE_EXTERNAL_OES, image);
    ::glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    std::array<std::array<uint8_t, 4U>, static_cast<size_t>(Picture::width) * Picture::height> pixels{};
    ::glReadPixels(0, 0, Picture::width, Picture::height, GL_RGBA, GL_UNSIGNED_BYTE, pixels.data());
    const GLenum error = ::glGetError();
    destroyImage(display, image);
    if(error != GL_NO_ERROR) { throw std::runtime_error(std::format("reading the screen failed: OpenGL error 0x{:x}", error)); }
    // The framebuffer starts with the top row, and so does what is drawn from it.
    Picture picture;
    for(uint32_t row = 0U; row < Picture::height; row++) {
      for(uint32_t column = 0U; column < Picture::width; column++) {
        const std::array<uint8_t, 4U>& pixel = pixels.at((static_cast<size_t>(row) * Picture::width) + column);
        picture.at(column, row) = Rgb{ .red = pixel[0], .green = pixel[1], .blue = pixel[2] };
      }
    }
    return picture;
  }

private:
  static void prepareDrawing() {
    const GLuint program = ::glCreateProgram();
    compileInto(program, GL_VERTEX_SHADER, vertexSource);
    compileInto(program, GL_FRAGMENT_SHADER, fragmentSource);
    ::glBindAttribLocation(program, 0U, "corner");
    ::glLinkProgram(program);
    GLint isLinked = GL_FALSE;
    ::glGetProgramiv(program, GL_LINK_STATUS, &isLinked);
    if(isLinked != GL_TRUE) { throw std::runtime_error("the shaders do not link"); }
    ::glUseProgram(program);
    ::glUniform2f(::glGetUniformLocation(program, "pixelSize"), 1.0F / static_cast<float>(Picture::width), 1.0F / static_cast<float>(Picture::height));

    std::array<GLuint, 2U> textures{};
    ::glGenTextures(static_cast<GLsizei>(textures.size()), textures.data());
    ::glBindTexture(GL_TEXTURE_2D, textures[0]);
    ::glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, Picture::width, Picture::height, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    GLuint target = 0U;
    ::glGenFramebuffers(1, &target);
    ::glBindFramebuffer(GL_FRAMEBUFFER, target);
    ::glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, textures[0], 0);
    if(::glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) { throw std::runtime_error("the GPU cannot draw into a texture"); }
    ::glViewport(0, 0, Picture::width, Picture::height);

    ::glBindTexture(GL_TEXTURE_EXTERNAL_OES, textures[1]);
    ::glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    ::glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);

    static constexpr std::array<GLfloat, 8U> corners{ -1.0F, -1.0F, 1.0F, -1.0F, -1.0F, 1.0F, 1.0F, 1.0F };
    ::glVertexAttribPointer(0U, 2, GL_FLOAT, GL_FALSE, 0, corners.data());
    ::glEnableVertexAttribArray(0U);
  }

  [[nodiscard]] EGLImageKHR import(const Card::Framebuffer& framebuffer) const {
    const drmModeFB2& info = framebuffer.get();
    const std::span<const uint32_t> handles = info.handles;
    if(handles[1] != 0U) { throw std::runtime_error("the screen's framebuffer has several planes, which is not supported"); }
    const UniqueFd memory = framebuffer.exportMemory(); // The image keeps its own reference.
    std::vector<EGLint> attributes{
      EGL_WIDTH,
      static_cast<EGLint>(info.width),
      EGL_HEIGHT,
      static_cast<EGLint>(info.height),
      EGL_LINUX_DRM_FOURCC_EXT,
      static_cast<EGLint>(info.pixel_format),
      EGL_DMA_BUF_PLANE0_FD_EXT,
      memory.get(),
      EGL_DMA_BUF_PLANE0_OFFSET_EXT,
      static_cast<EGLint>(std::span(info.offsets)[0]),
      EGL_DMA_BUF_PLANE0_PITCH_EXT,
      static_cast<EGLint>(std::span(info.pitches)[0]),
    };
    if((info.flags & static_cast<uint32_t>(DRM_MODE_FB_MODIFIERS)) != 0U) {
      attributes.insert(attributes.end(), {
                                              EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT,
                                              static_cast<EGLint>(info.modifier & 0xffffffffU),
                                              EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT,
                                              static_cast<EGLint>(info.modifier >> 32U),
                                          });
    }
    attributes.push_back(EGL_NONE);
    const EGLImageKHR image = createImage(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, attributes.data());
    requireEgl(image != EGL_NO_IMAGE_KHR, "importing the screen's framebuffer");
    return image;
  }

  EGLDisplay display;
  EGLContext context = EGL_NO_CONTEXT;
  PFNEGLCREATEIMAGEKHRPROC createImage = nullptr;
  PFNEGLDESTROYIMAGEKHRPROC destroyImage = nullptr;
  PFNGLEGLIMAGETARGETTEXTURE2DOESPROC setTextureImage = nullptr;
};

DrmScreen::DrmScreen() :
  card(std::make_unique<Card>()),
  shrinker(std::make_unique<Shrinker>()) {}

DrmScreen::~DrmScreen() = default;

std::optional<Picture> DrmScreen::read() {
  const std::unique_ptr<Card::Framebuffer> framebuffer = card->takeShown();
  if(!framebuffer) { return std::nullopt; }
  return shrinker->shrink(*framebuffer);
}
