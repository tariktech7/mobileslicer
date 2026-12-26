// App-seitige Host-Anbindung fuer MobileSlicer (Ersatz fuer JNI Host.hpp, nutzt orca_host aus orca_core.h)
#pragma once
#include <string>
#include <nlohmann/json.hpp>
#include "orca_core.h"

namespace orca {

using json = nlohmann::json;

class Host
{
public:
    static void attach(const orca_host *host);

    // Ereignis an die App (Fortschritt, Hinweise, Zustandsaenderungen). Beliebiger Thread.
    static void event(const std::string &kind, const json &data);
    // Rueckfrage an die App; blockiert bis zur Antwort.
    static json ask(const json &request);
    static void log(const std::string &msg);
};

} // namespace orca
