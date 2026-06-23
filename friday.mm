// ─────────────────────────────────────────────────────────────
//  FRIDAY — Native Mac Voice Assistant (C++/Objective-C++)
//  Wake: Double-tap ⌥ Option key
//  Build: ./build_friday.sh
// ─────────────────────────────────────────────────────────────

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <Speech/Speech.h>
#import <AVFoundation/AVFoundation.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>

#include <iostream>
#include <string>
#include <thread>
#include <atomic>
#include <mutex>
#include <vector>
#include <functional>
#include <regex>
#include <chrono>
#include <cstdlib>
#include <sstream>
#include <iomanip>
#include <curl/curl.h>

// ─────────────────────────────────────────────
// CONFIG
// ─────────────────────────────────────────────
static const std::string YOUR_API_KEY  = "YOUR_API_KEY";
static const std::string USER_NAME          = "Boss";
static const std::string ASSISTANT_NAME     = "Friday";
static const std::string VOICE              = "Siri (Voice 4)"; // Samantha (US female)
static const int         SPEECH_RATE        = 185;
static const double      DOUBLE_TAP_WINDOW  = 0.45;  // seconds between taps

// ─────────────────────────────────────────────
// GLOBALS
// ─────────────────────────────────────────────
static std::atomic<bool>  g_jarvis_running{false};
static std::mutex         g_mutex;
static double             g_last_tap_time   = 0.0;
static CFMachPortRef      g_event_tap       = nullptr;

// ─────────────────────────────────────────────
// SPEAK (macOS NSSpeechSynthesizer)
// ─────────────────────────────────────────────
void speak(const std::string& text) {
    // Strip markdown
    std::string clean = std::regex_replace(text, std::regex("[*_`#]"), "");
    std::cout << "\n🤖  " << ASSISTANT_NAME << ": " << clean << "\n" << std::endl;

    NSString* nsText = [NSString stringWithUTF8String:clean.c_str()];
    NSSpeechSynthesizer* synth = [[NSSpeechSynthesizer alloc]
        initWithVoice:[NSString stringWithFormat:@"com.apple.speech.synthesis.voice.%s",
                       VOICE.c_str()]];
    [synth setRate:SPEECH_RATE];

    __block BOOL done = NO;
    [synth startSpeakingString:nsText];
    while ([synth isSpeaking]) {
        [NSThread sleepForTimeInterval:0.05];
    }
}

// ─────────────────────────────────────────────
// LISTEN (Apple SFSpeechRecognizer)
// ─────────────────────────────────────────────
std::string listen_once() {
    __block std::string result = "";
    __block BOOL done = NO;

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);

    SFSpeechRecognizer* recognizer = [[SFSpeechRecognizer alloc]
        initWithLocale:[NSLocale localeWithLocaleIdentifier:@"en-US"]];

    AVAudioEngine* engine = [[AVAudioEngine alloc] init];
    AVAudioInputNode* input = [engine inputNode];
    AVAudioFormat* fmt = [input outputFormatForBus:0];

    SFSpeechAudioBufferRecognitionRequest* req =
        [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    req.shouldReportPartialResults = NO;

    [input installTapOnBus:0 bufferSize:1024 format:fmt block:^(AVAudioPCMBuffer* buf, AVAudioTime* t) {
        [req appendAudioPCMBuffer:buf];
    }];

    std::cout << "🎙  Listening..." << std::endl;

    NSError* err = nil;
    [engine startAndReturnError:&err];
    if (err) {
        std::cout << "⚠️  Audio engine error\n";
        return "";
    }

    // Listen for up to 8 seconds
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [req endAudio];
    });

    [recognizer recognitionTaskWithRequest:req resultHandler:^(SFSpeechRecognitionResult* res, NSError* e) {
        if (res.isFinal || e) {
            if (res) {
                result = [res.bestTranscription.formattedString UTF8String];
            }
            [engine stop];
            [input removeTapOnBus:0];
            dispatch_semaphore_signal(sem);
        }
    }];

    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)));

    if (!result.empty())
        std::cout << "🗣  " << USER_NAME << ": " << result << std::endl;

    return result;
}

// ─────────────────────────────────────────────
// CURL HELPERS
// ─────────────────────────────────────────────
static size_t write_cb(char* ptr, size_t size, size_t nmemb, std::string* data) {
    data->append(ptr, size * nmemb);
    return size * nmemb;
}

std::string http_get(const std::string& url) {
    CURL* c = curl_easy_init();
    std::string resp;
    if (!c) return resp;
    curl_easy_setopt(c, CURLOPT_URL, url.c_str());
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, write_cb);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, &resp);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, 5L);
    curl_easy_setopt(c, CURLOPT_SSL_VERIFYPEER, 1L);
    curl_easy_perform(c);
    curl_easy_cleanup(c);
    return resp;
}

std::string http_post(const std::string& url,
                      const std::string& body,
                      const std::vector<std::string>& headers) {
    CURL* c = curl_easy_init();
    std::string resp;
    if (!c) return resp;
    struct curl_slist* hdrs = nullptr;
    for (auto& h : headers) hdrs = curl_slist_append(hdrs, h.c_str());
    curl_easy_setopt(c, CURLOPT_URL, url.c_str());
    curl_easy_setopt(c, CURLOPT_HTTPHEADER, hdrs);
    curl_easy_setopt(c, CURLOPT_POSTFIELDS, body.c_str());
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, write_cb);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, &resp);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, 20L);
    curl_easy_setopt(c, CURLOPT_SSL_VERIFYPEER, 1L);
    curl_easy_perform(c);
    curl_slist_free_all(hdrs);
    curl_easy_cleanup(c);
    return resp;
}

// ─────────────────────────────────────────────
// SIMPLE JSON EXTRACT (no full parser needed)
// ─────────────────────────────────────────────
std::string json_extract(const std::string& json, const std::string& key) {
    std::string search = "\"" + key + "\"";
    auto pos = json.find(search);
    if (pos == std::string::npos) return "";
    pos = json.find(":", pos);
    if (pos == std::string::npos) return "";
    pos = json.find("\"", pos);
    if (pos == std::string::npos) return "";
    auto end = json.find("\"", pos + 1);
    while (end != std::string::npos && json[end-1] == '\\')
        end = json.find("\"", end + 1);
    if (end == std::string::npos) return "";
    std::string val = json.substr(pos + 1, end - pos - 1);
    // unescape
    std::string out;
    for (size_t i = 0; i < val.size(); ++i) {
        if (val[i] == '\\' && i+1 < val.size()) {
            if (val[i+1] == 'n') { out += '\n'; ++i; }
            else if (val[i+1] == 't') { out += '\t'; ++i; }
            else if (val[i+1] == '"') { out += '"'; ++i; }
            else if (val[i+1] == '\\') { out += '\\'; ++i; }
            else out += val[i];
        } else out += val[i];
    }
    return out;
}

// ─────────────────────────────────────────────
// WEB SEARCH (DuckDuckGo instant)
// ─────────────────────────────────────────────
std::string web_search(const std::string& query) {
    // URL encode
    CURL* c = curl_easy_init();
    if (!c) return "";
    char* enc = curl_easy_escape(c, query.c_str(), (int)query.size());
    std::string url = "https://api.duckduckgo.com/?q=" + std::string(enc) +
                      "&format=json&no_html=1&skip_disambig=1";
    curl_free(enc);
    curl_easy_cleanup(c);
    std::string resp = http_get(url);
    std::string abstract = json_extract(resp, "AbstractText");
    if (!abstract.empty()) return abstract.substr(0, 300);
    std::string answer = json_extract(resp, "Answer");
    if (!answer.empty()) return answer.substr(0, 300);
    return "";
}

// ─────────────────────────────────────────────
// CLAUDE API
// ─────────────────────────────────────────────
static std::vector<std::pair<std::string,std::string>> g_history; // role, content

std::string ask_claude(const std::string& user_input, const std::string& web_ctx = "") {
    std::string content = user_input;
    if (!web_ctx.empty())
        content += "\\n\\n[Web search result: " + web_ctx + "]";

    g_history.push_back({"user", content});
    if (g_history.size() > 20)
        g_history.erase(g_history.begin());

    // Build messages JSON
    std::string messages = "[";
    for (size_t i = 0; i < g_history.size(); ++i) {
        if (i) messages += ",";
        messages += "{\"role\":\"" + g_history[i].first + "\",\"content\":\"";
        // escape content
        for (char ch : g_history[i].second) {
            if (ch == '"') messages += "\\\"";
            else if (ch == '\n') messages += "\\n";
            else if (ch == '\r') messages += "\\r";
            else if (ch == '\\') messages += "\\\\";
            else messages += ch;
        }
        messages += "\"}";
    }
    messages += "]";

    std::string system_prompt =
        "You are " + ASSISTANT_NAME + ", a highly capable, witty, and efficient personal AI assistant for " +
        USER_NAME + ". You are inspired by Friday from Iron Man — intelligent, composed, and slightly warm. "
        "You run natively on their Mac as a voice assistant. "
        "Keep all responses concise and conversational — under 60 words — since they will be spoken aloud. "
        "No bullet points, no markdown, no formatting. Speak naturally. "
        "Be helpful, occasionally witty, and address the user as " + USER_NAME + " when appropriate.";

    // escape system prompt
    std::string sys_escaped;
    for (char ch : system_prompt) {
        if (ch == '"') sys_escaped += "\\\"";
        else if (ch == '\n') sys_escaped += "\\n";
        else sys_escaped += ch;
    }

    std::string body = "{\"model\":\"claude-opus-4-5\","
                       "\"max_tokens\":200,"
                       "\"system\":\"" + sys_escaped + "\","
                       "\"messages\":" + messages + "}";

    std::vector<std::string> headers = {
        "Content-Type: application/json",
        "x-api-key: " + ANTHROPIC_API_KEY,
        "anthropic-version: 2023-06-01"
    };

    std::string resp = http_post("https://api.anthropic.com/v1/messages", body, headers);
    std::string reply = json_extract(resp, "text");

    if (reply.empty()) reply = "I encountered an issue reaching my brain. Please try again.";
    g_history.push_back({"assistant", reply});
    return reply;
}

// ─────────────────────────────────────────────
// SYSTEM COMMANDS
// ─────────────────────────────────────────────
bool contains(const std::string& s, const std::string& sub) {
    return s.find(sub) != std::string::npos;
}

std::string to_lower(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(), ::tolower);
    return s;
}

// returns "" if not a system command
std::string handle_system(const std::string& raw) {
    std::string t = to_lower(raw);

    // App map
    std::vector<std::pair<std::string,std::string>> apps = {
        {"safari","Safari"},{"chrome","Google Chrome"},{"firefox","Firefox"},
        {"mail","Mail"},{"messages","Messages"},{"facetime","FaceTime"},
        {"spotify","Spotify"},{"music","Music"},{"notes","Notes"},
        {"reminders","Reminders"},{"calendar","Calendar"},{"finder","Finder"},
        {"terminal","Terminal"},{"vs code","Visual Studio Code"},{"vscode","Visual Studio Code"},
        {"slack","Slack"},{"zoom","Zoom"},{"whatsapp","WhatsApp"},
        {"photos","Photos"},{"calculator","Calculator"},
        {"settings","System Preferences"},{"preferences","System Preferences"},
    };

    if (contains(t,"open") || contains(t,"launch") || contains(t,"start")) {
        for (auto& [kw, app] : apps) {
            if (contains(t, kw)) {
                std::string cmd = "open -a \"" + app + "\"";
                system(cmd.c_str());
                return "Opening " + app + " for you, " + USER_NAME + ".";
            }
        }
    }

    // Volume
    if (contains(t,"volume")) {
        if (contains(t,"mute") || contains(t,"silent")) {
            system("osascript -e 'set volume output muted true'");
            return "Muted, " + USER_NAME + ".";
        }
        if (contains(t,"max") || contains(t,"full")) {
            system("osascript -e 'set volume output volume 100'");
            return "Volume maxed out.";
        }
        std::regex num_re("(\\d+)");
        std::smatch m;
        if (std::regex_search(t, m, num_re)) {
            int vol = std::min(100, std::stoi(m[1]));
            std::string cmd = "osascript -e 'set volume output volume " + std::to_string(vol) + "'";
            system(cmd.c_str());
            return "Volume set to " + std::to_string(vol) + ".";
        }
    }

    // Lock
    if (contains(t,"lock") && contains(t,"screen")) {
        system("pmset displaysleepnow");
        return "Locking your screen, " + USER_NAME + ".";
    }

    // Sleep
    if (t == "sleep" || contains(t,"go to sleep") || contains(t,"sleep mac")) {
        speak("Going to sleep. Goodnight, " + USER_NAME + ".");
        system("pmset sleepnow");
        return "__SLEEP__";
    }

    // Screenshot
    if (contains(t,"screenshot")) {
        auto now = std::chrono::system_clock::now();
        auto t_c = std::chrono::system_clock::to_time_t(now);
        std::ostringstream ss;
        ss << std::put_time(std::localtime(&t_c), "%Y%m%d_%H%M%S");
        std::string path = std::string(getenv("HOME")) + "/Desktop/screenshot_" + ss.str() + ".png";
        system(("screencapture " + path).c_str());
        return "Screenshot saved to your Desktop.";
    }

    // Time / date
    if ((contains(t,"what") || contains(t,"tell me")) &&
        (contains(t,"time") || contains(t,"date"))) {
        auto now = std::chrono::system_clock::now();
        auto t_c = std::chrono::system_clock::to_time_t(now);
        std::ostringstream ss;
        ss << std::put_time(std::localtime(&t_c), "It's %I:%M %p on %A, %B %d.");
        return ss.str();
    }

    return ""; // not a system command
}

// ─────────────────────────────────────────────
// NEEDS WEB SEARCH?
// ─────────────────────────────────────────────
bool needs_search(const std::string& t) {
    std::vector<std::string> triggers = {
        "search","look up","google","find","what is","who is",
        "latest","news","current","weather","price","score",
        "when did","how much","definition"
    };
    std::string lo = to_lower(t);
    for (auto& kw : triggers)
        if (contains(lo, kw)) return true;
    return false;
}

// ─────────────────────────────────────────────
// MAIN JARVIS LOOP
// ─────────────────────────────────────────────
void run_jarvis() {
    auto now_h = [] {
        auto now = std::chrono::system_clock::now();
        auto t_c = std::chrono::system_clock::to_time_t(now);
        return std::localtime(&t_c)->tm_hour;
    };
    int h = now_h();
    std::string greeting = (h < 12) ? "Good morning" : (h < 17) ? "Good afternoon" : "Good evening";
    speak(greeting + ", " + USER_NAME + ". " + ASSISTANT_NAME + " online. How can I help you?");

    while (true) {
        std::string input = listen_once();
        if (input.empty()) {
            speak("I didn't catch that. Could you repeat?");
            continue;
        }

        std::string lo = to_lower(input);

        // Exit
        if (contains(lo,"bye jarvis") || contains(lo,"goodbye") ||
            contains(lo,"shut down") || contains(lo,"exit jarvis")) {
            speak("Goodbye, " + USER_NAME + ". Have a great day.");
            break;
        }

        // System command
        std::string sys = handle_system(input);
        if (!sys.empty()) {
            if (sys != "__SLEEP__") speak(sys);
            continue;
        }

        // Web search
        std::string web_ctx;
        if (needs_search(input)) {
            std::string q = std::regex_replace(input,
                std::regex("\\b(search|look up|google|find|what is|who is)\\b",
                           std::regex_constants::icase), "");
            web_ctx = web_search(q);
        }

        // Claude
        std::string reply = ask_claude(input, web_ctx);
        speak(reply);
    }

    g_jarvis_running = false;
}

// ─────────────────────────────────────────────
// DOUBLE-TAP HOTKEY (CGEventTap — Option key)
// ─────────────────────────────────────────────
CGEventRef event_callback(CGEventTapProxy, CGEventType type, CGEventRef event, void*) {
    if (type == kCGEventFlagsChanged) {
        CGEventFlags flags = CGEventGetFlags(event);
        bool opt_down = (flags & kCGEventFlagMaskAlternate) != 0;
        if (opt_down) {
            double now = CFAbsoluteTimeGetCurrent();
            if (now - g_last_tap_time < DOUBLE_TAP_WINDOW) {
                g_last_tap_time = 0;
                std::lock_guard<std::mutex> lock(g_mutex);
                if (!g_jarvis_running) {
                    g_jarvis_running = true;
                    std::thread([] {
                        run_jarvis();
                        g_jarvis_running = false;
                    }).detach();
                }
            } else {
                g_last_tap_time = now;
            }
        }
    }
    return event;
}

// ─────────────────────────────────────────────
// ENTRY POINT
// ─────────────────────────────────────────────
int main() {
    curl_global_init(CURL_GLOBAL_DEFAULT);

    std::cout << "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n";
    std::cout << "  " << ASSISTANT_NAME << " is ready, " << USER_NAME << ".\n";
    std::cout << "  Double-tap ⌥ Option key to wake Friday.\n";
    std::cout << "  Say 'bye Friday' or 'goodbye' to dismiss.\n";
    std::cout << "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n";

    if (YOUR_API_KEY == "<API_KEY_HERE>")
        std::cout << "\n⚠️  Add your Anthropic API key in friday.mm before building!\n\n";

    // Request speech recognition permission
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus s) {
        if (s != SFSpeechRecognizerAuthorizationStatusAuthorized)
            std::cout << "⚠️  Speech recognition not authorized.\n";
    }];

    // Set up CGEventTap
    CGEventMask mask = CGEventMaskBit(kCGEventFlagsChanged);
    g_event_tap = CGEventTapCreate(kCGSessionEventTap,
                                   kCGHeadInsertEventTap,
                                   kCGEventTapOptionDefault,
                                   mask,
                                   event_callback,
                                   nullptr);
    if (!g_event_tap) {
        std::cerr << "❌  Could not create event tap.\n"
                  << "   Grant Accessibility in System Settings → Privacy & Security → Accessibility\n";
        return 1;
    }

    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_event_tap, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), src, kCFRunLoopCommonModes);
    CGEventTapEnable(g_event_tap, true);

    [[NSApplication sharedApplication] activateIgnoringOtherApps:YES];
    CFRunLoopRun();

    curl_global_cleanup();
    return 0;
}

