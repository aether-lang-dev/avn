/* Hand free heap pages back to the OS after a commit. See the extern in
 * module.ae. Returns 1 when pages were released, 0 when there was nothing to
 * release or the C library has no malloc_trim (only glibc does). */
#include <stdlib.h>
#ifdef __GLIBC__
#include <malloc.h>
#endif

int avn_release_free_heap(void) {
#ifdef __GLIBC__
    return malloc_trim(0);
#else
    return 0;
#endif
}
