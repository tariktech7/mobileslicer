#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <cmath>
#include <thread>
#include <atomic>

int main() {
    std::vector<double> vals = {1.0, 2.0, 3.0};
    std::atomic<int> sum{0};
    std::thread worker([&]() {
        double acc = 0.0;
        for (double v : vals) acc += std::sqrt(v * v);
        sum.store(static_cast<int>(acc));
    });
    worker.join();
    std::string msg = "arm64-apple-ios C++20 toolchain ok: sum=" + std::to_string(sum.load());
    std::puts(msg.c_str());
    return sum.load() == 6 ? 0 : 1;
}
