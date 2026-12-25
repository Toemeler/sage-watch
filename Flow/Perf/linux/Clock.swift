import Glibc

func clock_gettime_nsec_np(_ id: clockid_t) -> UInt64 {
    var t = timespec()
    clock_gettime(id, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
}
