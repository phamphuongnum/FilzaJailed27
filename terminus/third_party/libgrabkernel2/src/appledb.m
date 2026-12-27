//
//  appledb.m
//  libgrabkernel2
//
//  Created by Dhinak G on 3/4/24.
//

#import <Foundation/Foundation.h>
#import <sys/utsname.h>
#if !TARGET_OS_OSX
#import <UIKit/UIKit.h>
#endif
#import <sys/sysctl.h>
#import "utils.h"

#define BASE_URL @"https://api.appledb.dev/ios/"
#define ALL_VERSIONS BASE_URL @"main.json.xz"

NSArray *hostsNeedingAuth = @[@"adcdownload.apple.com", @"download.developer.apple.com", @"developer.apple.com"];

static inline NSString *apiURLForBuild(NSString *osStr, NSString *build) {
    return [NSString stringWithFormat:@"https://api.appledb.dev/ios/%@;%@.json", osStr, build];
}

static NSData *makeSynchronousRequest(NSString *url, NSError **error) {
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSData *data = nil;
    __block NSError *taskError = nil;
    NSURLSessionConfiguration *configuration =
        NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.timeoutIntervalForRequest = 30;
    configuration.timeoutIntervalForResource = 90;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];

    NSURLSessionDataTask *task = [session dataTaskWithURL:[NSURL URLWithString:url]
                                        completionHandler:^(NSData *taskData, NSURLResponse *response, NSError *error) {
                                            NSHTTPURLResponse *http =
                                                [response isKindOfClass:NSHTTPURLResponse.class] ?
                                                    (NSHTTPURLResponse *)response : nil;
                                            data = taskData;
                                            taskError = error;
                                            if (!taskError && (!http || http.statusCode < 200 || http.statusCode >= 300)) {
                                                taskError = [NSError errorWithDomain:NSURLErrorDomain
                                                    code:NSURLErrorBadServerResponse userInfo:nil];
                                                data = nil;
                                            }
                                            dispatch_semaphore_signal(semaphore);
                                        }];
    [task resume];

    if (dispatch_semaphore_wait(semaphore,
            dispatch_time(DISPATCH_TIME_NOW, 95 * NSEC_PER_SEC)) != 0) {
        [task cancel];
        taskError = [NSError errorWithDomain:NSURLErrorDomain
            code:NSURLErrorTimedOut userInfo:nil];
        data = nil;
    }
    [session finishTasksAndInvalidate];

    if (error) {
        *error = taskError;
    }

    return data;
}

static NSString *bestLinkFromSources(NSArray<NSDictionary<NSString *, id> *> *sources, NSString *modelIdentifier, bool *isOTA) {
    for (NSDictionary<NSString *, id> *source in sources) {
        if (![source[@"deviceMap"] containsObject:modelIdentifier]) {
            DBGLOG("Skipping source that does not include device: %s\n", [source[@"deviceMap"] componentsJoinedByString:@", "].UTF8String);
            continue;
        }

        if (![@[@"ota", @"ipsw"] containsObject:source[@"type"]]) {
            DBGLOG("Skipping source type: %s\n", [source[@"type"] UTF8String]);
            continue;
        }

        if ([source[@"type"] isEqualToString:@"ota"] && source[@"prerequisiteBuild"]) {
            // ignore deltas
            DBGLOG("Skipping OTA source with prerequisite build: %s\n", [source[@"prerequisiteBuild"] UTF8String]);
            continue;
        }

        for (NSDictionary<NSString *, id> *link in source[@"links"]) {
            NSURL *url = [NSURL URLWithString:link[@"url"]];
            if ([hostsNeedingAuth containsObject:url.host]) {
                DBGLOG("Skipping link that needs authentication: %s\n", url.absoluteString.UTF8String);
                continue;
            }

            if (![link[@"active"] boolValue]) {
                DBGLOG("Skipping inactive link: %s\n", url.absoluteString.UTF8String);
                continue;
            }

            if (isOTA) {
                *isOTA = [source[@"type"] isEqualToString:@"ota"];
            }
            LOG("Found firmware URL: %s (OTA: %s)\n", url.absoluteString.UTF8String, *isOTA ? "yes" : "no");
            return link[@"url"];
        }

        DBGLOG("No suitable links found for source: %s\n", [source[@"name"] UTF8String]);
    }

    return nil;
}

static NSString *getFirmwareURLFromAll(NSString *osStr, NSString *build, NSString *modelIdentifier, bool *isOTA) {
    NSError *error = nil;
    NSData *compressed = makeSynchronousRequest(ALL_VERSIONS, &error);
    if (error) {
        ERRLOG("Failed to fetch API data: %s\n", error.localizedDescription.UTF8String);
        return nil;
    }

    NSData *decompressed = [compressed decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmLZMA error:&error];
    if (error) {
        ERRLOG("Failed to decompress API data: %s\n", error.localizedDescription.UTF8String);
        return nil;
    }

    NSArray *json = [NSJSONSerialization JSONObjectWithData:decompressed options:0 error:&error];
    if (error) {
        ERRLOG("Failed to parse API data: %s\n", error.localizedDescription.UTF8String);
        return nil;
    }

    for (NSDictionary<NSString *, id> *firmware in json) {
        if ([firmware[@"osStr"] isEqualToString:osStr] && [firmware[@"build"] isEqualToString:build]) {
            NSString *firmwareURL = bestLinkFromSources(firmware[@"sources"], modelIdentifier, isOTA);
            if (!firmwareURL) {
                DBGLOG("No suitable links found for firmware: %s\n", [firmware[@"key"] UTF8String]);
            } else {
                return firmwareURL;
            }
        }
    }

    return nil;
}

static NSString *getFirmwareURLFromDirect(NSString *osStr, NSString *build, NSString *modelIdentifier, bool *isOTA) {
    NSString *apiURL = apiURLForBuild(osStr, build);
    if (!apiURL) {
        ERRLOG("Failed to get API URL!\n");
        return nil;
    }

    NSError *error = nil;
    NSData *data = makeSynchronousRequest(apiURL, &error);
    if (error) {
        ERRLOG("Failed to fetch API data: %s\n", error.localizedDescription.UTF8String);
        return nil;
    }

    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (error) {
        ERRLOG("Failed to parse API data: %s\n", error.localizedDescription.UTF8String);
        return nil;
    }

    NSString *firmwareURL = bestLinkFromSources(json[@"sources"], modelIdentifier, isOTA);
    if (!firmwareURL) {
        return nil;
    }

    return firmwareURL;
}

/* Exact-build pin: appledb's per-build endpoint can lag a firmware release
 * (iOS 27.0.1 / 24A446 returned 404), while its all-versions fallback is a
 * ~70 MB download that exceeds the on-device resource timeout. Pin the Apple
 * CDN URL for the Terminus H13 targets so the small range-based download
 * works. iPhone13,2 and iPhone13,3 share one restore image; iPhone13,1 has
 * its own. 24A437 is the 27.0 release for iPhone13,1. */
static NSString *getFirmwareURLForPinnedBuild(NSString *osStr, NSString *build,
                                              NSString *modelIdentifier,
                                              bool *isOTA) {
    if (![osStr isEqualToString:@"iOS"] || !modelIdentifier.length) {
        return nil;
    }
    NSString *url = nil;
    if ([build isEqualToString:@"24A446"]) {
        if ([modelIdentifier isEqualToString:@"iPhone13,1"]) {
            url = @"https://updates.cdn-apple.com/2026FallFCS/d1cd8e9c-7afc-42aa-99d4-dda92b9fe9db/iPhone13,1_27.0.1_24A446_Restore.ipsw";
        } else if ([modelIdentifier isEqualToString:@"iPhone13,2"] ||
                   [modelIdentifier isEqualToString:@"iPhone13,3"]) {
            url = @"https://updates.cdn-apple.com/2026FallFCS/8cd410bb-bddb-4483-8638-ac75d2c5e944/iPhone13,2,iPhone13,3_27.0.1_24A446_Restore.ipsw";
        }
    } else if ([build isEqualToString:@"24A437"] &&
               [modelIdentifier isEqualToString:@"iPhone13,1"]) {
        url = @"https://updates.cdn-apple.com/2026FallFCS/fd5697d0-e809-40f4-85b7-31c2efab25c1/iPhone13,1_27.0_24A437_Restore.ipsw";
    }
    if (url && isOTA) *isOTA = false;
    return url;
}

// Every usable link for the device, restore images before full OTA images.
static void appendCandidates(NSMutableArray<NSDictionary *> *out, NSArray<NSDictionary<NSString *, id> *> *sources,
                             NSString *modelIdentifier) {
    for (NSString *type in @[@"ipsw", @"ota"]) {
        for (NSDictionary<NSString *, id> *source in sources) {
            if (![source isKindOfClass:NSDictionary.class] || ![source[@"type"] isEqual:type]) continue;
            if (![source[@"deviceMap"] containsObject:modelIdentifier]) continue;
            if ([type isEqualToString:@"ota"] && source[@"prerequisiteBuild"]) continue;
            for (NSDictionary<NSString *, id> *link in source[@"links"]) {
                NSURL *url = [NSURL URLWithString:link[@"url"]];
                if (!url || [hostsNeedingAuth containsObject:url.host] || ![link[@"active"] boolValue]) continue;
                [out addObject:@{@"url": link[@"url"], @"ota": @([type isEqualToString:@"ota"])}];
            }
        }
    }
}

// Second index, used when AppleDB cannot be reached or has no entry.
static void appendIPSWMeCandidate(NSMutableArray<NSDictionary *> *out, NSString *build, NSString *modelIdentifier) {
    NSString *api = [NSString stringWithFormat:@"https://api.ipsw.me/v4/ipsw/%@/%@", modelIdentifier, build];
    NSError *error = nil;
    NSData *data = makeSynchronousRequest(api, &error);
    if (!data) {
        ERRLOG("ipsw.me lookup failed: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    NSString *url = [json isKindOfClass:NSDictionary.class] ? json[@"url"] : nil;
    if ([url isKindOfClass:NSString.class] && url.length) {
        [out addObject:@{@"url": url, @"ota": @NO}];
    }
}

NSArray<NSDictionary *> *getFirmwareCandidatesFor(NSString *osStr, NSString *build, NSString *modelIdentifier) {
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    NSString *pinnedURL = getFirmwareURLForPinnedBuild(osStr, build,
                                                        modelIdentifier, NULL);
    if (pinnedURL) {
        LOG("Using pinned firmware URL: %s\n", pinnedURL.UTF8String);
        [candidates addObject:@{@"url": pinnedURL, @"ota": @NO}];
    }
    NSError *error = nil;
    NSData *data = makeSynchronousRequest(apiURLForBuild(osStr, build), &error);
    if (!data) {
        ERRLOG("AppleDB lookup failed: %s\n", error.localizedDescription.UTF8String);
    } else {
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
        if ([json isKindOfClass:NSDictionary.class] && [json[@"sources"] isKindOfClass:NSArray.class]) {
            appendCandidates(candidates, json[@"sources"], modelIdentifier);
        }
        if (!candidates.count) {
            ERRLOG("AppleDB lists no firmware for %s %s\n", modelIdentifier.UTF8String, build.UTF8String);
        }
    }
    if (!candidates.count) appendIPSWMeCandidate(candidates, build, modelIdentifier);
    return candidates;
}

NSString *getFirmwareURLFor(NSString *osStr, NSString *build, NSString *modelIdentifier, bool *isOTA) {
    NSString *firmwareURL = getFirmwareURLForPinnedBuild(osStr, build,
                                                          modelIdentifier,
                                                          isOTA);
    if (!firmwareURL) {
        firmwareURL = getFirmwareURLFromDirect(osStr, build, modelIdentifier, isOTA);
    }
    if (!firmwareURL) {
        DBGLOG("Failed to get firmware URL from direct API, checking all versions...\n");
        firmwareURL = getFirmwareURLFromAll(osStr, build, modelIdentifier, isOTA);
    }

    if (!firmwareURL) {
        ERRLOG("Failed to find a firmware URL!\n");
        return nil;
    }

    return firmwareURL;
}

NSString *getFirmwareURL(bool *isOTA) {
    NSString *osStr = getOsStr();
    NSString *build = getBuild();
    NSString *modelIdentifier = getModelIdentifier();

    if (!osStr || !build || !modelIdentifier) {
        return nil;
    }

    return getFirmwareURLFor(osStr, build, modelIdentifier, isOTA);
}
