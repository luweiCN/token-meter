#ifndef TOKEN_METER_BRIDGE_H
#define TOKEN_METER_BRIDGE_H

#include <stdint.h>
#include <stdlib.h>

uint64_t TMStartPair(const char *directory, const char *seed, const char *name,
                     const char *relay, const char *invitation);
uint64_t TMStartReports(const char *directory, const char *seed, const char *source,
                        const char *host, const char *ranges, const char *pathPlan, int includeQuotaEstimates);
uint64_t TMStartQuotaPlan(const char *directory, const char *seed, const char *source, const char *input, const char *pathPlan);
uint64_t TMStartCodexResetQuery(const char *directory, const char *seed, const char *source, const char *input, const char *pathPlan);
uint64_t TMStartCodexResetSubmit(const char *directory, const char *seed, const char *source, const char *input, const char *pathPlan);
uint64_t TMStartCodexAuto(const char *directory, const char *seed, const char *source, const char *input, const char *pathPlan);
uint64_t TMCheckPaths(const char *directory, const char *seed, const char *source, const char *paths);
// Returned strings belong to the caller and must be freed with free().
char *TMNext(uint64_t operation);
void TMClose(uint64_t operation);
char *TMListSources(const char *directory);
char *TMRemoveSource(const char *directory, const char *source);
#endif
