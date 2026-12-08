using System;
using System.Diagnostics;
using System.Security.Cryptography;

namespace Amazon.Lambda.RuntimeSupport.Helpers
{
    /// <summary>
    /// Trace ID generator used for SnapStart restored execution environments.
    /// </summary>
    /// <remarks>
    /// By default <see cref="Activity"/> generates trace IDs from an in-memory, per-thread pseudo-random
    /// generator. A SnapStart snapshot captures that generator's state, so every execution environment restored
    /// from the same snapshot continues the same sequence and produces the same trace IDs. This generator reads
    /// from the operating system's cryptographic random source instead, which Lambda reseeds after restore.
    /// </remarks>
    internal static class SnapStartTraceIdGenerator
    {
        /// <summary>
        /// Sets <see cref="Activity.TraceIdGenerator"/> to the SnapStart safe generator, unless a generator is
        /// already set. Leaving an existing generator in place keeps one the function set during initialization.
        /// </summary>
        /// <returns>True if the generator was set; false if a generator was already set.</returns>
        internal static bool TrySetTraceIdGenerator()
        {
            if (Activity.TraceIdGenerator != null)
            {
                return false;
            }

            Activity.TraceIdGenerator = GenerateTraceId;
            return true;
        }

        /// <summary>
        /// Creates a trace ID from 16 cryptographically random bytes.
        /// </summary>
        internal static ActivityTraceId GenerateTraceId()
        {
            Span<byte> bytes = stackalloc byte[16];
            RandomNumberGenerator.Fill(bytes);
            return ActivityTraceId.CreateFromBytes(bytes);
        }
    }
}
