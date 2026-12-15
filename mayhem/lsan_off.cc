// Leaks are not the defect class we fuzz for; ASan and UBSan stay fully on.
extern "C" int __lsan_is_turned_off() { return 1; }
