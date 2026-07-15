/*
  entity_gl — offscreen toon renderer for the coop entity (phase 2)

     obj file ---> flat-normal tri soup (vbo: pos3 normal3 per vert)
                         |
     CGL headless ctx -> fbo (rgba8 + depth) -> toon frag (4 band cel)
                         |
     glReadPixels ------+---> --png   frame.png (alpha bg, for eyeballing)
                         |---> --bench render+readback timing
                         |---> --kitty stream frames over the kitty
                               graphics protocol (raw rgba, base64 chunks)

  mac-only for now: CGL gives a real GL 3.2+ core context with no window.
*/

#define GL_SILENCE_DEPRECATION
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>

#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <chrono>
#include <thread>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

namespace termite {

struct vec3 {
  float x = 0, y = 0, z = 0;
};

static vec3 sub(vec3 a, vec3 b) { return { a.x - b.x, a.y - b.y, a.z - b.z }; }

static vec3 cross(vec3 a, vec3 b) {
  return { a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x };
}

static vec3 normalize(vec3 v) {
  float l = std::sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
  if (l == 0) return v;
  return { v.x / l, v.y / l, v.z / l };
}

class mesh {
public:
  bool load(const std::string& path) {
    std::ifstream in(path);
    if (!in) return false;
    std::vector<vec3> verts;
    std::vector<std::vector<int>> faces;
    std::string line;
    while (std::getline(in, line)) {
      if (line.rfind("v ", 0) == 0) {
        vec3 v;
        if (std::sscanf(line.c_str(), "v %f %f %f", &v.x, &v.y, &v.z) == 3) {
          verts.push_back(v);
        }
      } else if (line.rfind("f ", 0) == 0) {
        std::istringstream ss(line.substr(2));
        std::vector<int> idx;
        std::string tok;
        while (ss >> tok) {
          int i = std::atoi(tok.c_str());
          if (i < 0) i = (int)verts.size() + 1 + i;
          if (i > 0) idx.push_back(i - 1);
        }
        if (idx.size() >= 3) faces.push_back(idx);
      }
    }
    if (verts.empty() || faces.empty()) return false;

    vec3 lo = { 1e9f, 1e9f, 1e9f }, hi = { -1e9f, -1e9f, -1e9f };
    for (auto& v : verts) {
      lo.x = std::min(lo.x, v.x); hi.x = std::max(hi.x, v.x);
      lo.y = std::min(lo.y, v.y); hi.y = std::max(hi.y, v.y);
      lo.z = std::min(lo.z, v.z); hi.z = std::max(hi.z, v.z);
    }
    float extent = std::max({ hi.x - lo.x, hi.y - lo.y, hi.z - lo.z });
    if (extent == 0) extent = 1;
    vec3 mid = { (lo.x + hi.x) / 2, (lo.y + hi.y) / 2, (lo.z + hi.z) / 2 };
    for (auto& v : verts) {
      v.x = (v.x - mid.x) * 2 / extent;
      v.y = (v.y - mid.y) * 2 / extent;
      v.z = (v.z - mid.z) * 2 / extent;
    }

    for (auto& f : faces) {
      for (size_t k = 1; k + 1 < f.size(); k++) {
        vec3 a = verts[f[0]], b = verts[f[k]], c = verts[f[k + 1]];
        vec3 n = normalize(cross(sub(b, a), sub(c, a)));
        push(a, n); push(b, n); push(c, n);
        tri_count++;
      }
    }
    return true;
  }

  int get_tri_count() const { return tri_count; }
  const std::vector<float>& get_data() const { return data; }

private:
  void push(vec3 p, vec3 n) {
    data.insert(data.end(), { p.x, p.y, p.z, n.x, n.y, n.z });
  }
  std::vector<float> data;
  int tri_count = 0;
};

// column-major mat4, only what the spin needs
class mat4 {
public:
  float m[16] = { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };

  static mat4 rotate_x(float a) {
    mat4 r;
    r.m[5] = std::cos(a); r.m[6] = std::sin(a);
    r.m[9] = -std::sin(a); r.m[10] = std::cos(a);
    return r;
  }
  static mat4 rotate_y(float a) {
    mat4 r;
    r.m[0] = std::cos(a); r.m[2] = -std::sin(a);
    r.m[8] = std::sin(a); r.m[10] = std::cos(a);
    return r;
  }
  static mat4 rotate_z(float a) {
    mat4 r;
    r.m[0] = std::cos(a); r.m[1] = std::sin(a);
    r.m[4] = -std::sin(a); r.m[5] = std::cos(a);
    return r;
  }
  static mat4 scale(float s) {
    mat4 r;
    r.m[0] = r.m[5] = s;
    r.m[10] = -s * 0.5f; // squash z into clip range, flip toward camera
    return r;
  }

  mat4 mul(const mat4& o) const {
    mat4 r;
    for (int c = 0; c < 4; c++) {
      for (int rw = 0; rw < 4; rw++) {
        float acc = 0;
        for (int k = 0; k < 4; k++) acc += m[k * 4 + rw] * o.m[c * 4 + k];
        r.m[c * 4 + rw] = acc;
      }
    }
    return r;
  }
};

static const char* VERT_SRC = R"(#version 150
in vec3 inPos;
in vec3 inNormal;
uniform mat4 uMvp;
out vec3 vNormal;
void main() {
  vNormal = mat3(uMvp) * inNormal;
  gl_Position = uMvp * vec4(inPos, 1.0);
}
)";

// house cel look: 3 greys + red shadow band, half-lambert
static const char* FRAG_SRC = R"(#version 150
in vec3 vNormal;
out vec4 fragColor;
const vec3 LIGHT = normalize(vec3(0.42, 0.78, 0.46));
void main() {
  float t = dot(normalize(vNormal), LIGHT) * 0.5 + 0.5;
  vec3 col = t > 0.80 ? vec3(0.96)
           : t > 0.62 ? vec3(0.87)
           : t > 0.38 ? vec3(0.61)
           : vec3(0.95, 0.2, 0.3);
  fragColor = vec4(col, 1.0);
}
)";

class renderer {
public:
  bool init(int width, int height, const std::string& obj_path) {
    w = width;
    h = height;
    if (!geo.load(obj_path)) {
      std::fprintf(stderr, "entity_gl: cannot load %s\n", obj_path.c_str());
      return false;
    }

    // CGL: pick a hw-accelerated core-profile format, no drawable attached
    CGLPixelFormatAttribute attrs[] = {
      kCGLPFAAccelerated,
      kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
      kCGLPFAColorSize, (CGLPixelFormatAttribute)24,
      kCGLPFAAlphaSize, (CGLPixelFormatAttribute)8,
      kCGLPFADepthSize, (CGLPixelFormatAttribute)24,
      (CGLPixelFormatAttribute)0,
    };
    CGLPixelFormatObj pix = nullptr;
    GLint npix = 0;
    if (CGLChoosePixelFormat(attrs, &pix, &npix) != kCGLNoError || !pix) {
      std::fprintf(stderr, "entity_gl: no pixel format\n");
      return false;
    }
    if (CGLCreateContext(pix, nullptr, &ctx) != kCGLNoError) {
      std::fprintf(stderr, "entity_gl: context creation failed\n");
      return false;
    }
    CGLDestroyPixelFormat(pix);
    CGLSetCurrentContext(ctx);

    prog = link(VERT_SRC, FRAG_SRC);
    if (!prog) return false;
    mvp_loc = glGetUniformLocation(prog, "uMvp");

    glGenVertexArrays(1, &vao);
    glBindVertexArray(vao);
    glGenBuffers(1, &vbo);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    auto& data = geo.get_data();
    glBufferData(GL_ARRAY_BUFFER, data.size() * sizeof(float), data.data(), GL_STATIC_DRAW);
    GLint pos = glGetAttribLocation(prog, "inPos");
    GLint nrm = glGetAttribLocation(prog, "inNormal");
    glEnableVertexAttribArray(pos);
    glVertexAttribPointer(pos, 3, GL_FLOAT, GL_FALSE, 24, (void*)0);
    glEnableVertexAttribArray(nrm);
    glVertexAttribPointer(nrm, 3, GL_FLOAT, GL_FALSE, 24, (void*)12);

    // fbo: rgba8 color + depth rbo, our whole "screen"
    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glGenTextures(1, &color_tex);
    glBindTexture(GL_TEXTURE_2D, color_tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, color_tex, 0);
    glGenRenderbuffers(1, &depth_rbo);
    glBindRenderbuffer(GL_RENDERBUFFER, depth_rbo);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, w, h);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, depth_rbo);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
      std::fprintf(stderr, "entity_gl: fbo incomplete\n");
      return false;
    }

    glEnable(GL_DEPTH_TEST);
    glViewport(0, 0, w, h);
    pixels.resize((size_t)w * h * 4);
    return true;
  }

  const char* gl_version() const { return (const char*)glGetString(GL_VERSION); }
  int get_tri_count() const { return geo.get_tri_count(); }

  // renders one spin frame and reads it back; returns rgba rows top-first
  const std::vector<unsigned char>& render_frame(int frame, float bob) {
    glClearColor(0, 0, 0, 0);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glUseProgram(prog);

    mat4 spin = mat4::rotate_z(frame * 0.007f)
                    .mul(mat4::rotate_y(frame * 0.017f))
                    .mul(mat4::rotate_x(frame * 0.011f));
    mat4 mvp = mat4::scale(0.82f).mul(spin);
    mvp.m[13] += bob;
    glUniformMatrix4fv(mvp_loc, 1, GL_FALSE, mvp.m);

    glBindVertexArray(vao);
    glDrawArrays(GL_TRIANGLES, 0, geo.get_tri_count() * 3);
    glFinish();

    glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, pixels.data());
    flip_rows();
    return pixels;
  }

private:
  GLuint compile(GLenum kind, const char* src) {
    GLuint s = glCreateShader(kind);
    glShaderSource(s, 1, &src, nullptr);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
      char log[2048];
      glGetShaderInfoLog(s, sizeof(log), nullptr, log);
      std::fprintf(stderr, "entity_gl: shader error: %s\n", log);
      return 0;
    }
    return s;
  }

  GLuint link(const char* vs_src, const char* fs_src) {
    GLuint vs = compile(GL_VERTEX_SHADER, vs_src);
    GLuint fs = compile(GL_FRAGMENT_SHADER, fs_src);
    if (!vs || !fs) return 0;
    GLuint p = glCreateProgram();
    glAttachShader(p, vs);
    glAttachShader(p, fs);
    glLinkProgram(p);
    GLint ok = 0;
    glGetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
      std::fprintf(stderr, "entity_gl: link failed\n");
      return 0;
    }
    return p;
  }

  void flip_rows() {
    size_t stride = (size_t)w * 4;
    std::vector<unsigned char> tmp(stride);
    for (int r = 0; r < h / 2; r++) {
      unsigned char* top = pixels.data() + r * stride;
      unsigned char* bot = pixels.data() + (h - 1 - r) * stride;
      std::memcpy(tmp.data(), top, stride);
      std::memcpy(top, bot, stride);
      std::memcpy(bot, tmp.data(), stride);
    }
  }

  int w = 0, h = 0;
  CGLContextObj ctx = nullptr;
  mesh geo;
  GLuint prog = 0, vao = 0, vbo = 0, fbo = 0, color_tex = 0, depth_rbo = 0;
  GLint mvp_loc = -1;
  std::vector<unsigned char> pixels;
};

// ::::::::::::::::::::: kitty graphics protocol :::::::::::::::::::::

static const char B64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static std::string b64_encode(const unsigned char* data, size_t len) {
  std::string out;
  out.reserve((len + 2) / 3 * 4);
  for (size_t i = 0; i < len; i += 3) {
    unsigned v = data[i] << 16;
    if (i + 1 < len) v |= data[i + 1] << 8;
    if (i + 2 < len) v |= data[i + 2];
    out += B64[(v >> 18) & 63];
    out += B64[(v >> 12) & 63];
    out += (i + 1 < len) ? B64[(v >> 6) & 63] : '=';
    out += (i + 2 < len) ? B64[v & 63] : '=';
  }
  return out;
}

// transmit + place raw rgba at the cursor; retransmitting the same id
// replaces the previous frame (good enough for the experiment; the kitty
// animation api a=f/a=a is the flicker-free upgrade)
static void kitty_send_frame(FILE* tty, int id, int w, int h,
                             const std::vector<unsigned char>& rgba) {
  std::string payload = b64_encode(rgba.data(), rgba.size());
  const size_t CHUNK = 4096;
  size_t off = 0;
  bool first = true;
  while (off < payload.size()) {
    size_t n = std::min(CHUNK, payload.size() - off);
    bool last = off + n >= payload.size();
    std::fprintf(tty, "\x1b_G");
    if (first) {
      std::fprintf(tty, "a=T,f=32,s=%d,v=%d,i=%d,q=2,m=%d", w, h, id, last ? 0 : 1);
      first = false;
    } else {
      std::fprintf(tty, "m=%d", last ? 0 : 1);
    }
    std::fputc(';', tty);
    std::fwrite(payload.data() + off, 1, n, tty);
    std::fprintf(tty, "\x1b\\");
    off += n;
  }
  std::fflush(tty);
}

static void kitty_delete(FILE* tty, int id) {
  std::fprintf(tty, "\x1b_Ga=d,d=i,i=%d,q=2\x1b\\", id);
  std::fflush(tty);
}

} // namespace termite

int main(int argc, char** argv) {
  using namespace termite;
  std::string mode = argc > 1 ? argv[1] : "--help";
  std::string obj_path = argc > 2 ? argv[2] : "";
  int size = 240;

  if (mode == "--help" || obj_path.empty()) {
    std::printf(
        "entity_gl --png <model.obj> <out.png> [frame]\n"
        "entity_gl --bench <model.obj> [frames]\n"
        "entity_gl --kitty <model.obj> [seconds] [fps]\n");
    return mode == "--help" ? 0 : 1;
  }

  renderer r;
  if (!r.init(size, size, obj_path)) return 1;
  std::fprintf(stderr, "entity_gl: GL %s, %d tris, %dx%d fbo\n",
               r.gl_version(), r.get_tri_count(), size, size);

  if (mode == "--png") {
    if (argc < 4) return 1;
    int frame = argc > 4 ? std::atoi(argv[4]) : 90;
    auto& px = r.render_frame(frame, 0.0f);
    // stb_image_write: png encoder, rows top-first, stride w*4
    if (!stbi_write_png(argv[3], size, size, 4, px.data(), size * 4)) {
      std::fprintf(stderr, "entity_gl: png write failed\n");
      return 1;
    }
    std::printf("wrote %s\n", argv[3]);
    return 0;
  }

  if (mode == "--bench") {
    int frames = argc > 3 ? std::atoi(argv[3]) : 300;
    auto t0 = std::chrono::steady_clock::now();
    for (int f = 0; f < frames; f++) {
      r.render_frame(f, std::sin(f * 0.08f) * 0.05f);
    }
    auto t1 = std::chrono::steady_clock::now();
    double ms = std::chrono::duration<double, std::milli>(t1 - t0).count() / frames;
    std::printf("%d frames, %.3f ms/frame (render+readback), max %.0f fps\n",
                frames, ms, 1000.0 / ms);
    return 0;
  }

  if (mode == "--kitty") {
    int seconds = argc > 3 ? std::atoi(argv[3]) : 8;
    int fps = argc > 4 ? std::atoi(argv[4]) : 24;
    FILE* tty = stdout;
    const int id = 4242;
    int total = seconds * fps;
    auto frame_dur = std::chrono::microseconds(1000000 / fps);
    auto next = std::chrono::steady_clock::now();
    for (int f = 0; f < total; f++) {
      auto& px = r.render_frame(f * 2, std::sin(f * 0.08f) * 0.05f);
      kitty_send_frame(tty, id, size, size, px);
      if (f == 0) std::fprintf(stderr, "streaming %ds at %dfps...\n", seconds, fps);
      next += frame_dur;
      std::this_thread::sleep_until(next);
    }
    kitty_delete(tty, id);
    std::fclose(tty);
    return 0;
  }

  std::fprintf(stderr, "entity_gl: unknown mode %s\n", mode.c_str());
  return 1;
}
