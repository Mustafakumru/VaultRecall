namespace VaultRecall.Api.Http;

/// <summary>
/// Read-only pass-through that throws <see cref="BodyTooLargeException"/> once more than <c>maxBytes</c> have been
/// read. Wraps the (already decompressed) request body so a gzip bomb is cut off at the limit no matter what
/// Content-Length or the compressed size claimed.
/// </summary>
internal sealed class MaxLengthReadStream(Stream inner, long maxBytes) : Stream
{
    private long _read;

    public override bool CanRead => true;
    public override bool CanSeek => false;
    public override bool CanWrite => false;
    public override long Length => throw new NotSupportedException();

    public override long Position
    {
        get => _read;
        set => throw new NotSupportedException();
    }

    public override int Read(byte[] buffer, int offset, int count) => Count(inner.Read(buffer, offset, count));

    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) =>
        Count(await inner.ReadAsync(buffer, cancellationToken).ConfigureAwait(false));

    public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
        ReadAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();

    public override void Flush()
    {
    }

    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

    public override void SetLength(long value) => throw new NotSupportedException();

    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

    private int Count(int n)
    {
        _read += n;
        return _read > maxBytes ? throw new BodyTooLargeException(maxBytes) : n;
    }
}

internal sealed class BodyTooLargeException(long maxBytes)
    : IOException($"Request body exceeds {maxBytes} bytes after decompression.");
