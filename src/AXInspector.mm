/*
 This file is part of TrollVNC
 Copyright (c) 2025 82Flex <82flex@gmail.com> and contributors

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License version 2
 as published by the Free Software Foundation.

 This program is distributed in the hope that it will be useful,
 but WITHOUT ANY WARRANTY; without even the implied warranty of
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 GNU General Public License for more details.

 You should have received a copy of the GNU General Public License
 along with this program. If not, see <https://www.gnu.org/licenses/>.
*/

/*
 AXInspector probes the private accessibility translator that XCUITest and
 Accessibility Inspector use. It is deliberately written against runtime
 lookups only: iOS 15 and 16 ship different revisions of AXRuntime and
 AccessibilityPlatformTranslation, and a missing class or selector must be a
 reported probe failure, never a crash.
*/

#import "AXInspector.h"

#import <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

#define TVAXLog(fmt, ...) fprintf(stderr, "[AXProbe] " fmt "\n", ##__VA_ARGS__)

// AXPTranslator request types (AccessibilityPlatformTranslation).
static const uint64_t kAXRequestAttribute = 2;
static const uint64_t kAXRequestFrontmost = 4;

// AX attribute numbers.
static const uint64_t kAXAttributeBundleIdentifier = 6;
static const uint64_t kAXAttributeUserTestingSnapshot = 52;

// UIAccessibility native attributes used by the snapshot.
static const int64_t kAXNativeAutomationType = 5058;
static const int64_t kAXNativeClassName = 5003;
static const int64_t kAXNativeIsElement = 2016;
static const int64_t kAXNativeLabel = 2001;
static const int64_t kAXNativeValue = 2006;
static const int64_t kAXNativeNumberValue = 5059;
static const int64_t kAXNativeIdentifier = 5019;
static const int64_t kAXNativePlaceholder = 5043;
static const int64_t kAXNativeTraits = 2004;
static const int64_t kAXNativeFrame = 2003;
static const int64_t kAXNativeActivation = 2007;
static const int64_t kAXNativeContextID = 2021;
static const int64_t kAXNativeExpanded = 2114;
static const int64_t kAXNativeCustomActions = 2036;
static const int64_t kAXNativeHelp = 2188;
static const int64_t kAXNativeHint = 2002;
static const int64_t kAXNativeURL = 2020;
static const int64_t kAXNativeSelectedRange = 2005;
static const int64_t kAXNativeVisibleFrame = 2057;

static BOOL sLoaded;
static BOOL sAvailability;
static NSString *sReason;

static void *sAXRuntime;
static void *sAXTranslation;
static Class sTranslatorClass;
static Class sRequestClass;
static Class sTranslationObjectClass;

static CFTypeRef sSystemWide;
static int (*sSetMessagingTimeout)(CFTypeRef, float);
static Boolean (*sAutomationEnabled)(void);
static void (*sSetAutomationEnabled)(Boolean);
static Boolean (*sApplicationEnabled)(void);
static void (*sSetApplicationEnabled)(Boolean);

static BOOL sWeEnabledAutomation;
static BOOL sWeEnabledApplication;

static NSString *TVMarkerPath(void) {
    return @"/var/mobile/Library/Caches/com.82flex.trollvnc.ax-switches";
}

static void TVLoad(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sAXRuntime = dlopen("/System/Library/PrivateFrameworks/AXRuntime.framework/AXRuntime", RTLD_NOW);
        sAXTranslation = dlopen("/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/"
                                "AccessibilityPlatformTranslation",
                                RTLD_NOW);
        void *accessibility = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW);

        if (accessibility) {
            sAutomationEnabled = (Boolean (*)(void))dlsym(accessibility, "_AXSAutomationEnabled");
            sSetAutomationEnabled = (void (*)(Boolean))dlsym(accessibility, "_AXSSetAutomationEnabled");
            sApplicationEnabled = (Boolean (*)(void))dlsym(accessibility, "_AXSApplicationAccessibilityEnabled");
            sSetApplicationEnabled =
                (void (*)(Boolean))dlsym(accessibility, "_AXSApplicationAccessibilitySetEnabled");
        }
        if (sAXRuntime) {
            sSetMessagingTimeout = (int (*)(CFTypeRef, float))dlsym(sAXRuntime, "AXUIElementSetMessagingTimeout");
        }

        sTranslatorClass = NSClassFromString(@"AXPTranslator");
        sRequestClass = NSClassFromString(@"AXPTranslatorRequest");
        sTranslationObjectClass = NSClassFromString(@"AXPTranslationObject");

        sLoaded = (sAXRuntime != NULL && sAXTranslation != NULL && sTranslatorClass != Nil &&
                   sRequestClass != Nil && sTranslationObjectClass != Nil);
    });
}

static BOOL TVEnableSwitches(NSMutableArray<NSString *> *changed) {
    if (sAutomationEnabled && sSetAutomationEnabled && !sAutomationEnabled()) {
        sSetAutomationEnabled(true);
        sWeEnabledAutomation = YES;
        [changed addObject:@"automation"];
    }
    if (sApplicationEnabled && sSetApplicationEnabled && !sApplicationEnabled()) {
        sSetApplicationEnabled(true);
        sWeEnabledApplication = YES;
        [changed addObject:@"application"];
    }
    if (changed.count > 0) {
        [[NSData dataWithBytes:"1" length:1] writeToFile:TVMarkerPath() atomically:YES];
    }
    return YES;
}

static BOOL TVSystemWide(void) {
    if (sSystemWide)
        return YES;
    CFTypeRef (*createSystemWide)(void) =
        (CFTypeRef (*)(void))dlsym(sAXRuntime, "AXUIElementCreateSystemWide");
    if (!createSystemWide) {
        sReason = @"AXUIElementCreateSystemWide is missing";
        return NO;
    }
    sSystemWide = createSystemWide();
    if (!sSystemWide) {
        sReason = @"AXUIElementCreateSystemWide returned NULL";
        return NO;
    }
    if (sSetMessagingTimeout) {
        sSetMessagingTimeout(sSystemWide, 2.0f);
    }
    return YES;
}

static id TVTranslationObject(uint64_t pid, uint64_t objectID, BOOL application) {
    @try {
        id object = [[sTranslationObjectClass alloc] init];
        [object setValue:@(pid) forKey:@"pid"];
        [object setValue:@(objectID) forKey:@"objectID"];
        [object setValue:@(application) forKey:@"isApplicationElement"];
        [object setValue:@NO forKey:@"didPopuldateAppInfo"];
        return object;
    } @catch (NSException *exception) {
        sReason = [NSString stringWithFormat:@"AXPTranslationObject KVC failed: %@", exception.reason];
        return nil;
    }
}

static id TVRequest(uint64_t type, uint64_t attribute, id translation, NSDictionary *parameters) {
    @try {
        id request = [[sRequestClass alloc] init];
        [request setValue:@(type) forKey:@"requestType"];
        [request setValue:@(attribute) forKey:@"attributeType"];
        [request setValue:@(0) forKey:@"actionType"];
        [request setValue:@(2) forKey:@"clientType"];
        if (translation) {
            [request setValue:translation forKey:@"translation"];
        }
        if (parameters) {
            [request setValue:parameters forKey:@"parameters"];
        }
        return request;
    } @catch (NSException *exception) {
        sReason = [NSString stringWithFormat:@"AXPTranslatorRequest KVC failed: %@", exception.reason];
        return nil;
    }
}

static id TVProcess(id request) {
    if (!request) {
        sReason = @"request is nil";
        return nil;
    }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id translator = [(id)sTranslatorClass performSelector:@selector(sharedInstance)];
    if (!translator) {
        sReason = @"AXPTranslator.sharedInstance is nil";
        return nil;
    }
    if (![translator respondsToSelector:@selector(processTranslatorRequest:)]) {
        sReason = @"AXPTranslator does not implement processTranslatorRequest:";
        return nil;
    }
    @try {
        return [translator performSelector:@selector(processTranslatorRequest:) withObject:request];
    } @catch (NSException *exception) {
        sReason = [NSString stringWithFormat:@"processTranslatorRequest: threw %@: %@", exception.name,
                                             exception.reason];
        return nil;
    }
#pragma clang diagnostic pop
}

static id TVValue(id response, NSString *key) {
    if (!response)
        return nil;
    @try {
        return [response valueForKey:key];
    } @catch (NSException *exception) {
        return nil;
    }
}

static NSDictionary *TVDescribeObject(id object) {
    if (!object)
        return nil;
    NSMutableDictionary *description = [NSMutableDictionary dictionary];
    description[@"class"] = NSStringFromClass([object class]);
    NSArray<NSString *> *keys = @[ @"pid", @"objectID", @"isApplicationElement", @"bundleId" ];
    for (NSString *key in keys) {
        @try {
            id value = [object valueForKey:key];
            if (value && value != [NSNull null]) {
                description[key] = value;
            }
        } @catch (NSException *exception) {
        }
    }
    return description;
}

static NSInteger TVCountNodes(id value, BOOL *truncated) {
    if ([value isKindOfClass:[NSArray class]]) {
        NSInteger count = 0;
        for (id child in (NSArray *)value) {
            count += TVCountNodes(child, truncated);
        }
        return count;
    }
    if (![value isKindOfClass:[NSDictionary class]]) {
        return 0;
    }
    NSDictionary *node = (NSDictionary *)value;
    NSInteger count = 1;
    id children = node[@"UIAccessibilitySnapshotKeyChildren"];
    NSNumber *declared = node[@"UIAccessibilitySnapshotKeyChildrenCount"];
    if ([children isKindOfClass:[NSArray class]]) {
        for (id child in (NSArray *)children) {
            count += TVCountNodes(child, truncated);
        }
    }
    if (declared.integerValue > 0 && (![children isKindOfClass:[NSArray class]] || [children count] == 0)) {
        if (truncated)
            *truncated = YES;
    }
    return count;
}

static NSArray<NSNumber *> *TVSnapshotAttributes(void) {
    return @[
        @(kAXNativeAutomationType), @(kAXNativeClassName), @(kAXNativeIsElement), @(kAXNativeLabel),
        @(kAXNativeValue), @(kAXNativeNumberValue), @(kAXNativeIdentifier), @(kAXNativePlaceholder),
        @(kAXNativeTraits), @(kAXNativeFrame), @(kAXNativeActivation), @(kAXNativeContextID),
        @(kAXNativeExpanded), @(kAXNativeCustomActions), @(kAXNativeHelp), @(kAXNativeHint),
        @(kAXNativeURL), @(kAXNativeSelectedRange), @(kAXNativeVisibleFrame)
    ];
}

@implementation AXInspector

+ (NSDictionary<NSString *, id> *)probe {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    sReason = nil;
    sAvailability = NO;

    NSProcessInfo *process = [NSProcessInfo processInfo];
    NSOperatingSystemVersion version = process.operatingSystemVersion;
    result[@"ios"] = [NSString stringWithFormat:@"%ld.%ld.%ld", (long)version.majorVersion,
                                                (long)version.minorVersion, (long)version.patchVersion];
    result[@"model"] = process.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"device";

    TVLoad();
    result[@"frameworks"] = @{
        @"AXRuntime" : @(sAXRuntime != NULL),
        @"AccessibilityPlatformTranslation" : @(sAXTranslation != NULL),
    };
    result[@"classes"] = @{
        @"AXPTranslator" : @(sTranslatorClass != Nil),
        @"AXPTranslatorRequest" : @(sRequestClass != Nil),
        @"AXPTranslationObject" : @(sTranslationObjectClass != Nil),
    };
    if (!sLoaded) {
        result[@"available"] = @NO;
        result[@"error"] = sReason ?: @"private accessibility classes are unavailable";
        return result;
    }

    NSMutableDictionary *selectors = [NSMutableDictionary dictionary];
    if (sTranslatorClass) {
        selectors[@"sharedInstance"] = @([sTranslatorClass respondsToSelector:@selector(sharedInstance)]);
        selectors[@"processTranslatorRequest"] =
            @([sTranslatorClass instancesRespondToSelector:@selector(processTranslatorRequest:)]);
    }
    if (sRequestClass) {
        selectors[@"allowedDecodableClasses"] =
            @([sRequestClass respondsToSelector:@selector(allowedDecodableClasses)]);
    }
    result[@"selectors"] = selectors;

    NSMutableDictionary *switches = [NSMutableDictionary dictionary];
    switches[@"automationBefore"] = @(sAutomationEnabled ? sAutomationEnabled() : false);
    switches[@"applicationBefore"] = @(sApplicationEnabled ? sApplicationEnabled() : false);
    NSMutableArray<NSString *> *changed = [NSMutableArray array];
    TVEnableSwitches(changed);
    switches[@"changed"] = changed;
    switches[@"automationAfter"] = @(sAutomationEnabled ? sAutomationEnabled() : false);
    switches[@"applicationAfter"] = @(sApplicationEnabled ? sApplicationEnabled() : false);
    result[@"switches"] = switches;

    if (sSetMessagingTimeout && sSystemWide) {
        sSetMessagingTimeout(sSystemWide, 2.0f);
    }
    BOOL hasSystemWide = TVSystemWide();
    result[@"systemWide"] = @(hasSystemWide);
    if (!hasSystemWide) {
        result[@"available"] = @NO;
        result[@"error"] = sReason;
        return result;
    }

    // Request 1: frontmost application (requestType 4, displayId 0).
    id system = TVTranslationObject(0, 0, NO);
    id frontmostRequest = TVRequest(kAXRequestFrontmost, 0, system, @{@"displayId" : @0});
    id frontmostResponse = TVProcess(frontmostRequest);
    id frontmost = TVValue(frontmostResponse, @"resultData");
    result[@"frontmost"] = TVDescribeObject(frontmost) ?: (id)[NSNull null];
    if (!frontmost) {
        result[@"available"] = @NO;
        result[@"error"] = sReason ?: @"frontmost request returned no application";
        return result;
    }

    // Request 2: bundle identifier (attribute 6 on the application object).
    id bundleRequest = TVRequest(kAXRequestAttribute, kAXAttributeBundleIdentifier, frontmost, nil);
    id bundleResponse = TVProcess(bundleRequest);
    id bundleIdentifier = TVValue(bundleResponse, @"resultData");
    if ([bundleIdentifier isKindOfClass:[NSString class]]) {
        NSMutableDictionary *frontmostDescription = [result[@"frontmost"] mutableCopy];
        frontmostDescription[@"bundleId"] = bundleIdentifier;
        result[@"frontmost"] = frontmostDescription;
    }

    // Request 3: one accessibility snapshot (attribute 52, depth 8).
    NSDictionary *parameter = @{
        @"attributes" : TVSnapshotAttributes(),
        @"maxDepth" : @(30),
        @"maxChildren" : @(128),
        @"maxArrayCount" : @(128),
        @"traverseFromParentsToChildren" : @YES,
        @"snapshotKeyHonorModalViews" : @YES,
    };
    id snapshotRequest =
        TVRequest(kAXRequestAttribute, kAXAttributeUserTestingSnapshot, frontmost, @{@"parameter" : parameter});
    id snapshotResponse = TVProcess(snapshotRequest);
    id snapshotValue = TVValue(snapshotResponse, @"resultData");
    NSDictionary *snapshotResponseDescription = TVDescribeObject(snapshotResponse);
    if (snapshotResponseDescription) {
        result[@"snapshotResponse"] = snapshotResponseDescription;
    }
    BOOL truncated = NO;
    NSInteger nodes = TVCountNodes(snapshotValue, &truncated);
    result[@"snapshot"] = @{@"nodes" : @(nodes), @"truncated" : @(truncated)};
    result[@"snapshotClass"] = snapshotValue ? NSStringFromClass([snapshotValue class]) : @"nil";

    if (nodes > 0) {
        sAvailability = YES;
        result[@"available"] = @YES;
    } else {
        sAvailability = NO;
        result[@"available"] = @NO;
        result[@"error"] = sReason ?: @"snapshot returned no nodes";
    }
    return result;
}

+ (BOOL)isAvailable {
    return sAvailability;
}

+ (NSString *)unavailableReason {
    return sReason;
}

+ (void)shutdown {
    // Restore only the switches this process changed; leave the user's own
    // accessibility settings alone.
    if (sWeEnabledAutomation && sSetAutomationEnabled) {
        sSetAutomationEnabled(false);
    }
    if (sWeEnabledApplication && sSetApplicationEnabled) {
        sSetApplicationEnabled(false);
    }
    sWeEnabledAutomation = NO;
    sWeEnabledApplication = NO;
    [[NSFileManager defaultManager] removeItemAtPath:TVMarkerPath() error:nil];
}

@end
