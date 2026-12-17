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

#ifndef AXInspector_h
#define AXInspector_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Read-only accessibility inspector used by the `--ax-probe` diagnostic and,
/// later, by the `-X` automation API.
///
/// The implementation is intentionally defensive: every private class and
/// selector is looked up at runtime, and each step reports its own failure so
/// the probe can be run on iOS 15 and 16 without crashing.
@interface AXInspector : NSObject

/// Runs the full probe and returns a JSON-safe dictionary.
+ (NSDictionary<NSString *, id> *)probe;

/// Whether the last probe found a usable AX translator.
+ (BOOL)isAvailable;

/// Human-readable reason when `isAvailable` is NO.
+ (nullable NSString *)unavailableReason;

/// Restores the accessibility switches this process turned on.
+ (void)shutdown;

@end

NS_ASSUME_NONNULL_END

#endif /* AXInspector_h */
