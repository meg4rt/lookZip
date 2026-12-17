#define main lookzip_writer_invoke
#include "Native/SevenZipWriter.cpp"
#undef main
#include <malloc/malloc.h>
#include <mach/mach.h>
#include <sys/resource.h>
#include <signal.h>
#if __has_feature(address_sanitizer)
extern "C" size_t __sanitizer_get_current_allocated_bytes();
#endif

static void sample(int i) {
#if __has_feature(address_sanitizer)
    // malloc_zone_statistics does not measure live allocations under ASan.
    const auto live = __sanitizer_get_current_allocated_bytes();
#else
    malloc_statistics_t heap{};
    malloc_zone_statistics(nullptr, &heap);
    const auto live = heap.size_in_use;
#endif
    mach_task_basic_info_data_t info{};
    mach_msg_type_number_t count=MACH_TASK_BASIC_INFO_COUNT;
    task_info(mach_task_self(),MACH_TASK_BASIC_INFO,(task_info_t)&info,&count);
    int fds=0;
    for (int j=0;j<1024;j++) if (fcntl(j,F_GETFD)>=0) ++fds;
    fprintf(stderr,"round=%d live=%zu rss=%llu fd=%d\n",i,live,(unsigned long long)info.resident_size,fds);
}
int main(int argc,char **argv) {
    if (argc!=4) return 2;
    const int expected=atoi(argv[2]);
    const int rounds=atoi(argv[3]);
    if (expected==13) {
        signal(SIGXFSZ,SIG_IGN);
        struct rlimit lim;
        if (getrlimit(RLIMIT_FSIZE,&lim)) return 20;
        lim.rlim_cur=32768;
        if (setrlimit(RLIMIT_FSIZE,&lim)) return 21;
    }
    sample(0);
    for(int i=1;i<=rounds;i++) {
        rewind(stdin);
        failure=OutputError;
        int status=lookzip_writer_invoke(2,argv);
        if (status!=expected) {fprintf(stderr,"unexpected status %d != %d\n",status,expected);return 22;}
        if (unlink(argv[1]) && errno!=ENOENT) return 23;
        if (i==1||i==10||i%50==0||i==rounds) sample(i);
    }
    fprintf(stderr,"ready\n");
    // Let the driver inspect the live process before C++ teardown.
    if (const char *flag = getenv("LOOKZIP_NATIVE_LEAKS"); flag && std::string_view(flag) == "1") {
        for (int i = 0; i < 300; ++i) {
            if (access("sampled", F_OK) == 0) return 0;
            usleep(100000);
        }
        return 24;
    }
}
