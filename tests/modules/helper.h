typedef struct Pair { int first; int second; } Pair;
struct box { int number; int type; int (*handler)(int); };
enum mode { OFF, ON = 3 };
#define TWICE(x) ((x) * 2)
#define GREETING "from C"
#define BIG (1L << 33)
#define MASK ((unsigned char) 0x0F)
static inline int negate(int value) { return -value; }
