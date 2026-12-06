// v2.65.0 - Launcher nativo: execve del shim con argv[0]="busybox".
// El chequeo multi-call de busybox es por PREFIJO de argv[0];
// ProcessBuilder no permite spoofear argv[0], asi que este tiny
// launcher (NDK, misma toolchain que traceroute.c) lo fuerza.
#include <unistd.h>

// argv[1] = ruta absoluta al shim busybox (libbusybox.so en nativeLibraryDir)
// argv[2] = comando a ejecutar (sh -c)
int main(int argc, char **argv) {
    if (argc < 3) return 64;
    char *args[5];
    args[0] = (char *)"busybox";
    args[1] = (char *)"sh";
    args[2] = (char *)"-c";
    args[3] = argv[2];
    args[4] = NULL;
    execve(argv[1], args, environ);
    return 127;
}
