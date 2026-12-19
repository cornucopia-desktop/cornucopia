/* See LICENSE file for copyright and license details. */
/* tray items, between items.c and itemfiles.c */
#include <limits.h>

typedef enum { ItemPath, ItemLink } ItemKind;

typedef struct {
	ItemKind kind;
	char *uri;
	char *path; /* decoded; path items only */
	char *label;
	double x, y; /* the center */
	double velocityx, velocityy;
	int watch; /* its folder's; path items only */
	int suspect; /* its folder changed, so its file may be gone */
} Item;

typedef struct {
	Item *items;
	size_t count;
	char path[PATH_MAX + 32]; /* its state file */
	char *written; /* the file's text as last read or written, so a write of ours is not read back */
	int moved;     /* places changed since */
} ItemList;

extern ItemList itemlists[2]; /* TrayLeft, TrayRight */

/* items.c */
void freeitems(ItemList *list);
Item makeitem(const char *uri, double x, double y);
void forgethold(int side);
void takeout(int side, size_t index);
int renameitems(const char *oldpath, const char *newpath);
void stoppush(void);

/* itemfiles.c */
void watchfolders(void);
void writeitems(int side);
