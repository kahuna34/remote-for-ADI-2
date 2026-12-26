#include "../windows/runner/analyzer_device_match.h"
#include <cassert>
#include <iostream>

int main() {
  using namespace adi_capture;
  const std::vector<Device> devices = {
    {"ADI-2 Pro", "99000001", "endpoint-a"},
    {"ADI-2 Pro", "99000002", "endpoint-b"},
    {"ADI-2 Pro", "", "unknown"},
  };
  assert(Select(devices, "ADI-2 Pro (99000002)") == std::vector<size_t>{1});
  assert(Select(devices, "ADI-2 Pro (99000003)").empty());
  assert(Select({{"Renamed input", "99000001", "endpoint-c"}}, "ADI-2 Pro (99000001)").size() == 1);
  assert(Select({devices[2]}, "ADI-2 Pro (99000001)").empty());
  assert(Select({{"ADI-2 Pro", "", "USB_99000001"}}, "ADI-2 Pro (99000001)").size() == 1);
  assert(Select({{"ADI-2 Pro", "", "USB_199000001"}}, "ADI-2 Pro (99000001)").empty());
  assert(Select(devices, "ADI-2 Pro").size() == 3);
  assert(Select({devices[0], devices[0]}, "ADI-2 Pro (99000001)").size() == 2);
  // Bus-reported names of the RME Windows driver.
  assert(SerialInBusName("ADI-2 DAC (99000001)") == "99000001");
  assert(SerialInBusName("RME ADI-2/4 Pro SE (99000002)") == "99000002");
  assert(SerialInBusName("ADI-2 DAC").empty());
  assert(SerialInBusName("ADI-2 DAC (AF0D58)").empty());
  assert(SerialInBusName("Babyface Pro (99000001)").empty());
  assert(Select({{"SPDIF (RME ADI-2 DAC)", SerialInBusName("ADI-2 DAC (99000001)"), "endpoint"}},
      "ADI-2 DAC (99000001)").size() == 1);
  std::cout << "USB serial identity, unknown endpoint rejection and ambiguity: OK\n";
}
