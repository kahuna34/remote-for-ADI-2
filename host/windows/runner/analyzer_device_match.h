#ifndef RUNNER_ANALYZER_DEVICE_MATCH_H_
#define RUNNER_ANALYZER_DEVICE_MATCH_H_

#include <algorithm>
#include <cctype>
#include <regex>
#include <string>
#include <vector>

namespace adi_capture {
struct Device {
  std::string name, serial, id;
};
inline std::string SerialInName(const std::string& value) {
  static const std::regex serial(R"(\((\d+)\))");
  std::smatch match;
  return std::regex_search(value, match, serial) ? match[1].str() : "";
}
inline std::string Model(const std::string& value) {
  static const std::regex model(
      R"(ADI[-_ ]?2(?:/4|_4)?[-_ ]+(?:DAC|Pro)(?:[-_ ]+(?:EX|SE))?)", std::regex::icase);
  std::smatch match;
  if (!std::regex_search(value, match, model)) return {};
  std::string result;
  for (const unsigned char c : match.str()) {
    if (std::isalnum(c)) result += static_cast<char>(std::tolower(c));
  }
  return result;
}
// Only a complete "<ADI-2 model> (<digits>)" bus name identifies a device.
inline std::string SerialInBusName(const std::string& value) {
  static const std::regex name(
      R"(^\s*(?:RME\s+)?ADI-2(?:/4)?\s+(?:DAC|Pro)(?:\s+(?:FS|R|BE|SE|EX))*\s+\((\d+)\)\s*$)",
      std::regex::icase);
  std::smatch match;
  return std::regex_match(value, match, name) ? match[1].str() : "";
}
inline bool HasSerialToken(const std::string& value, const std::string& serial) {
  // SerialInName accepts digits only. No substring matches inside other serials.
  const std::regex token("(^|[^0-9])" + serial + "($|[^0-9])");
  return std::regex_search(value, token);
}
inline int Score(const Device& device, const std::string& target) {
  if (target.empty()) return 1;
  const auto wanted = SerialInName(target);
  if (!wanted.empty()) {
    const auto reported = device.serial.empty() ? SerialInName(device.name) : device.serial;
    if (!reported.empty()) return wanted == reported ? 2 : 0;
    if (HasSerialToken(device.id, wanted)) return 2;
    return 0;  // A requested USB serial may never fall back to a model name.
  }
  const auto model = Model(target);
  return !model.empty() && model == Model(device.name) ? 1 : 0;
}
inline std::vector<size_t> Select(const std::vector<Device>& devices, const std::string& target) {
  std::vector<size_t> result;
  int best = 0;
  for (size_t i = 0; i < devices.size(); ++i) {
    const int score = Score(devices[i], target);
    if (score > best) { best = score; result.clear(); }
    if (score > 0 && score == best) result.push_back(i);
  }
  return result;
}
}  // namespace adi_capture
#endif
