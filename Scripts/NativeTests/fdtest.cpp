#include <new>
#include <cstdlib>
#include <fcntl.h>
#include <unistd.h>
#include <cstring>
#include <cstdio>
// Only fail the first allocation after the target file has actually opened.
static bool armFail = false;
static bool injected = false;
static const char *target;
static int expectedFD = -1;
void *operator new(size_t n) {
    if (armFail && fcntl(expectedFD, F_GETFD) >= 0) {
        char path[1024]{};
        if (fcntl(expectedFD, F_GETPATH, path) == 0 && strcmp(path, target) == 0) {
            armFail = false;
            injected = true;
            throw std::bad_alloc();
        }
    }
    if (auto p=std::malloc(n)) return p;
    throw std::bad_alloc();
}
void operator delete(void *p) noexcept {std::free(p);}
#define main run_archiver
#include "Native/SevenZipWriter.cpp"
#undef main
int main(int argc, char **argv) {
    if (argc!=3) return 1;
    auto count=[] {
        int n=0;
        for (int i=0;i<1024;i++) n+=fcntl(i,F_GETFD)>=0;
        return n;
    };
    Request r;
    bool checking=!strcmp(argv[1],"verify");
    if(checking && create(r,argv[2])!=0) return 2;
    int before=count();
    expectedFD=open("/dev/null",O_RDONLY);
    close(expectedFD);
    target = argv[2];
    armFail=true;
    try {
        if(checking) verify(r,argv[2]); else create(r,argv[2]);
    } catch (const std::bad_alloc &) {
        armFail=false;
        char name[1024]{};
        int same=(fcntl(expectedFD,F_GETPATH,name)==0 && strcmp(name,argv[2])==0);
        fprintf(stderr,"stage=%s before=%d after=%d targetFdStillOpen=%d\n",argv[1],before,count(),same);
        return injected && !same && before == count() ? 0 : 4;
    }
    return 3;
}
