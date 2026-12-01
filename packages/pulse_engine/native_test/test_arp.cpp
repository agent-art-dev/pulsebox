// test_arp.cpp — gate arpeggiator: tempo-synced tick timing (stopped free-run
// and transport-aligned), rate table, gate length, note orders, chord gate,
// rhythm masks, note-off, arp-off hand-over, drums.
#include <string>
#include <vector>

#include "engine/engine.h"
#include "engine/test_hooks.h"
#include "test_common.h"

namespace {
constexpr int kSr = 48000;

struct Hit {
  long long frame;
  int note;
  float vel;
};
std::vector<Hit> arpHits(pe_engine* e, int part) {
  std::vector<Hit> v;
  const auto& log = pulse::internal::coreOf(e)->triggerLog();
  for (int i = 0; i < log.size(); ++i)
    if (log[i].part == part && log[i].step == -2) v.push_back(Hit{log[i].frame, log[i].note, log[i].velocity});
  return v;
}
int arpType(const char* name) {
  for (int i = 0; i < pe_table_count(PE_TABLE_ARP); ++i)
    if (std::string(pe_table_name(PE_TABLE_ARP, i)) == name) return i;
  return -1;
}
bool heldVoice(pe_engine* e, int part) {
  const auto& p = pulse::internal::coreOf(e)->part(part);
  for (int i = 0; i < pulse::kVoicesPerPart; ++i)
    if (p.voice(i).active && p.voice(i).gate) return true;
  return false;
}
pe_engine* makeArp(const char* type, float rate, float gate, int part = 10) {
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, 1u << part);
  pe_set_global_param(e, PE_G_ARP_ON, 1.0f);
  pe_set_global_param(e, PE_G_ARP_TYPE, static_cast<float>(arpType(type)));
  pe_set_global_param(e, PE_G_ARP_RATE, rate);
  pe_set_global_param(e, PE_G_ARP_GATE, gate);
  return e;
}

void testRates() {
  const int div[8] = {4, 8, 12, 16, 24, 32, 48, 64};
  for (int i = 0; i < 8; ++i) {
    pe_engine* e = makeArp("Up", i / 7.0f, 0.5f);
    pe_note_on(e, 10, 60, 1.0f);
    render(e, kSr * 2, 100);
    const auto h = arpHits(e, 10);
    const double tick = 24000.0 * 4.0 / div[i];
    CHECK(h.size() >= 3, "rate %d: hits", div[i]);
    for (size_t k = 0; k < h.size() && k < 6; ++k)
      CHECK(std::fabs(static_cast<double>(h[k].frame) - std::ceil(k * tick - 1e-9)) <= 1.0, "1/%d tick %zu at %lld", div[i], k,
            h[k].frame);
    pe_destroy(e);
  }
}

void testOrderAndGate() {
  pe_engine* e = makeArp("Up", 3 / 7.0f, 0.5f);  // 1/16 = 6000 samples
  pe_note_on(e, 10, 55, 0.9f);
  pe_note_on(e, 10, 48, 0.8f);
  pe_note_on(e, 10, 52, 0.7f);
  render(e, 3000, 100);
  CHECK(heldVoice(e, 10), "gate open at 3000");
  render(e, 300, 100);  // gate = (0.05 + 0.95*0.5) * 6000 = 3150
  CHECK(!heldVoice(e, 10), "gate closed at 3300");
  render(e, 6000 * 6, 100);
  const auto h = arpHits(e, 10);
  const int want[] = {48, 52, 55, 48, 52, 55, 48};
  for (int i = 0; i < 7 && i < static_cast<int>(h.size()); ++i) CHECK(h[i].note == want[i], "Up [%d] = %d", i, h[i].note);
  CHECK(h.size() >= 1 && h[0].vel == 0.8f, "note keeps its velocity");
  pe_note_off(e, 10, 48);
  pe_note_off(e, 10, 52);
  pe_note_off(e, 10, 55);
  const size_t n = arpHits(e, 10).size();
  render(e, 6000 * 4, 100);
  CHECK(arpHits(e, 10).size() == n && !heldVoice(e, 10), "note off stops the arp");
  pe_destroy(e);

  struct Case {
    const char* type;
    std::vector<int> want;
  };
  const Case cases[] = {{"Down", {64, 60, 57, 64, 60}},
                        {"Up-Down", {57, 60, 64, 60, 57, 60, 64}},
                        {"Down-Up", {64, 60, 57, 60, 64, 60}},
                        {"As Played", {60, 64, 57, 60}},
                        {"Up 2 Oct", {57, 60, 64, 69, 72, 76, 57}},
                        {"Up Stutter", {57, 57, 60, 60, 64, 64, 57}}};
  for (const Case& c : cases) {
    e = makeArp(c.type, 3 / 7.0f, 0.5f);
    pe_note_on(e, 10, 60, 1.0f);
    pe_note_on(e, 10, 64, 1.0f);
    pe_note_on(e, 10, 57, 1.0f);
    render(e, 6000 * static_cast<int>(c.want.size()) - 10, 128);
    const auto hh = arpHits(e, 10);
    CHECK(hh.size() == c.want.size(), "%s: %zu hits", c.type, hh.size());
    for (size_t i = 0; i < c.want.size() && i < hh.size(); ++i)
      CHECK(hh[i].note == c.want[i], "%s [%zu] = %d want %d", c.type, i, hh[i].note, c.want[i]);
    pe_destroy(e);
  }
  // Random: only held notes.
  e = makeArp("Random", 1.0f, 0.3f);
  pe_note_on(e, 10, 60, 1.0f);
  pe_note_on(e, 10, 67, 1.0f);
  render(e, kSr, 128);
  bool ok = true;
  for (const Hit& x : arpHits(e, 10)) ok = ok && (x.note == 60 || x.note == 67);
  CHECK(ok && arpHits(e, 10).size() > 20, "random picks held notes");
  pe_destroy(e);
}

void testChordGateAndMasks() {
  pe_engine* e = makeArp("Chord Gate", 3 / 7.0f, 0.5f);
  pe_note_on(e, 10, 60, 1.0f);
  pe_note_on(e, 10, 64, 1.0f);
  pe_note_on(e, 10, 67, 1.0f);
  render(e, 6000 * 4 - 10, 128);
  CHECK(arpHits(e, 10).size() == 12, "chord gate: 3 notes x 4 ticks (%zu)", arpHits(e, 10).size());
  pe_destroy(e);
  // Trance Gate A mask "x.xx.xx.x.xx.xx." -> ticks 0,2,3,5,6,8,10,11,13,14.
  e = makeArp("Trance Gate A", 3 / 7.0f, 0.4f);
  pe_note_on(e, 10, 60, 1.0f);
  render(e, 6000 * 16 - 10, 128);
  std::vector<int> ticks;
  for (const Hit& x : arpHits(e, 10)) ticks.push_back(static_cast<int>((x.frame + 10) / 6000));
  const std::vector<int> want = {0, 2, 3, 5, 6, 8, 10, 11, 13, 14};
  CHECK(ticks == want, "trance gate A rhythm (%zu hits)", ticks.size());
  pe_destroy(e);
  // Echo Fade: velocities 1, .75, .5, .25.
  e = makeArp("Echo Fade", 3 / 7.0f, 0.4f);
  pe_note_on(e, 10, 60, 1.0f);
  render(e, 6000 * 4 - 10, 128);
  const auto h = arpHits(e, 10);
  CHECK(h.size() == 4 && h[1].vel == 0.75f && h[3].vel == 0.25f, "echo fade velocities");
  pe_destroy(e);
}

void testTransportAligned() {
  pe_engine* e = makeArp("Up", 3 / 7.0f, 0.5f);
  pe_play(e);
  render(e, 6000 * 2 + 3000, 100);  // 50 % into a tick: too late, wait for the grid
  pe_note_on(e, 10, 60, 1.0f);
  render(e, 6000 * 3, 100);
  auto h = arpHits(e, 10);
  CHECK(!h.empty() && h[0].frame == 18000, "late note waits for the next grid tick (%lld)", h.empty() ? -1LL : h[0].frame);
  CHECK(h.size() >= 2 && h[1].frame == 24000, "grid continues");
  pe_destroy(e);
  e = makeArp("Up", 3 / 7.0f, 0.5f);
  pe_play(e);
  render(e, 6000 * 2 + 1000, 100);  // 17 % into the tick: fires immediately
  pe_note_on(e, 10, 60, 1.0f);
  render(e, 6000 * 2, 100);
  h = arpHits(e, 10);
  CHECK(!h.empty() && h[0].frame == 13000, "early note fires immediately (%lld)", h.empty() ? -1LL : h[0].frame);
  CHECK(h.size() >= 2 && h[1].frame == 18000, "then on the grid");
  // Gate 1.0 = legato until the next tick.
  pe_set_global_param(e, PE_G_ARP_GATE, 1.0f);
  render(e, 6000 * 2 - 100, 100);
  CHECK(heldVoice(e, 10), "full gate holds");
  pe_destroy(e);
}

void testHandOverAndDrums() {
  pe_engine* e = makeArp("Up", 3 / 7.0f, 0.3f);
  pe_note_on(e, 10, 60, 1.0f);
  render(e, 2100, 100);  // gate = (0.05 + 0.95 * 0.3) * 6000 = 2010
  CHECK(!heldVoice(e, 10), "arp gate short");
  pe_set_global_param(e, PE_G_ARP_ON, 0.0f);  // held note becomes sustained
  render(e, 20000, 100);
  CHECK(heldVoice(e, 10), "arp off: held note sustains");
  pe_note_off(e, 10, 60);
  render(e, 100, 100);
  CHECK(!heldVoice(e, 10), "and releases on note off");
  pe_destroy(e);
  // Drum roll: one trigger per tick.
  e = makeArp("Chord Gate", 5 / 7.0f, 0.5f, 1);
  pe_note_on(e, 1, 60, 1.0f);
  pe_note_on(e, 1, 62, 1.0f);
  render(e, 24000, 100);
  CHECK(arpHits(e, 1).size() == 8, "drum roll 1/32: 8 hits in a quarter (%zu)", arpHits(e, 1).size());
  CHECK(analyze(render(e, 1000)).finite, "finite");
  pe_all_notes_off(e);
  const size_t n = arpHits(e, 1).size();
  render(e, 24000, 100);
  CHECK(arpHits(e, 1).size() == n, "all notes off clears the arp");
  pe_destroy(e);
}

}  // namespace

int main() {
  testRates();
  testOrderAndGate();
  testChordGateAndMasks();
  testTransportAligned();
  testHandOverAndDrums();
  return finish("test_arp");
}
