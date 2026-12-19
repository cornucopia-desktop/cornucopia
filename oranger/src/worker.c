/* See LICENSE file for copyright and license details. */
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include "oranger.h"

/* One thread for work that may block. It does the jobs in the order asked and hands each back
 * through a pipe. */

static struct wl_list queue = { &queue, &queue }; /* Job.link: the jobs not begun; under queuelock */
static pthread_mutex_t queuelock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t queued = PTHREAD_COND_INITIALIZER;
static int stopping; /* under queuelock */
static pthread_t worker;
static int donepipe[2];
static struct wl_event_source *donesource;

void
queuejob(Job *job)
{
	pthread_mutex_lock(&queuelock);
	job->waiting = 1;
	wl_list_insert(queue.prev, &job->link);
	pthread_cond_signal(&queued);
	pthread_mutex_unlock(&queuelock);
}

/* returns whether the worker had not begun the job, and then never does: the caller frees it */
int
canceljob(Job *job)
{
	int canceled;

	pthread_mutex_lock(&queuelock);
	if ((canceled = job->waiting))
		wl_list_remove(&job->link);
	job->waiting = 0;
	pthread_mutex_unlock(&queuelock);
	return canceled;
}

static void *
dojobs(void *data)
{
	Job *job;
	ssize_t written;

	for (;;) {
		pthread_mutex_lock(&queuelock);
		while (wl_list_empty(&queue) && !stopping)
			pthread_cond_wait(&queued, &queuelock);
		if (stopping) {
			pthread_mutex_unlock(&queuelock);
			return NULL;
		}
		job = wl_container_of(queue.next, job, link);
		wl_list_remove(&job->link);
		job->waiting = 0;
		pthread_mutex_unlock(&queuelock);
		job->work(job);
		while ((written = write(donepipe[1], &job, sizeof(job))) < 0 && errno == EINTR)
			;
		if (written != sizeof(job)) {
			fprintf(stderr, "oranger: cannot hand back work, so no more images are read\n");
			return NULL;
		}
	}
}

static int
jobsdone(int descriptor, uint32_t mask, void *data)
{
	Job *job;

	while (read(descriptor, &job, sizeof(job)) == sizeof(job))
		job->done(job);
	return 0;
}

void
startworker(void)
{
	if (pipe(donepipe) || fcntl(donepipe[0], F_SETFL, O_NONBLOCK) || fcntl(donepipe[0], F_SETFD, FD_CLOEXEC)
			|| fcntl(donepipe[1], F_SETFD, FD_CLOEXEC))
		die("oranger: cannot make the worker's pipe");
	if (pthread_create(&worker, NULL, dojobs, NULL))
		die("oranger: cannot start the worker thread");
	donesource = wl_event_loop_add_fd(event_loop, donepipe[0], WL_EVENT_READABLE, jobsdone, NULL);
}

/* the worker ends once its job under way is done; the queued ones are never begun */
void
stopworker(void)
{
	pthread_mutex_lock(&queuelock);
	stopping = 1;
	pthread_cond_signal(&queued);
	pthread_mutex_unlock(&queuelock);
	pthread_join(worker, NULL);
	wl_event_source_remove(donesource);
}
