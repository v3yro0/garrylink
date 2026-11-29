using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Security.Authentication;
using System.Text.Json;

namespace GLink.Networking;

public static class SecureHttp
{
    public static HttpClient Client(Uri origin, string? pin)
    {
        if (!origin.IsAbsoluteUri || origin.Scheme != Uri.UriSchemeHttps || origin.UserInfo.Length != 0 ||
            origin.Query.Length != 0 || origin.Fragment.Length != 0 || origin.AbsolutePath != "/")
            throw new ArgumentException("Enter an HTTPS origin, such as https://directory.example.com/.");
        pin = Protocol.NormalizeFingerprint(pin);
        var handler = new HttpClientHandler { AllowAutoRedirect = false, UseProxy = false, UseCookies = false,
            SslProtocols=SslProtocols.Tls12|SslProtocols.Tls13, CheckCertificateRevocationList=pin is null };
        if (!string.IsNullOrEmpty(pin))
        {
            var expected = Convert.FromHexString(pin);
            handler.ServerCertificateCustomValidationCallback = (_, cert, _, _) =>
                cert is not null && ValidLeaf(cert) &&
                CryptographicOperations.FixedTimeEquals(expected, cert.GetCertHash(HashAlgorithmName.SHA256));
        }
        return new HttpClient(handler) { BaseAddress = origin, Timeout = Timeout.InfiniteTimeSpan };
    }

    public static bool ValidLeaf(X509Certificate2 certificate)
    {
        var now=DateTime.UtcNow;
        return now>=certificate.NotBefore.ToUniversalTime() && now<=certificate.NotAfter.ToUniversalTime() &&
            certificate.Extensions.OfType<X509EnhancedKeyUsageExtension>().All(extension =>
                extension.EnhancedKeyUsages.Cast<Oid>().Any(usage => usage.Value is "1.3.6.1.5.5.7.3.1" or "2.5.29.37.0"));
    }

    public static async Task<T> Read<T>(HttpResponseMessage response, CancellationToken cancellation)
    {
        if (response.Content.Headers.ContentLength > Protocol.MaxMessageBytes)
            throw new IOException("The remote response exceeded the protocol size limit.");
        using var stream = await response.Content.ReadAsStreamAsync(cancellation);
        var data = new byte[Protocol.MaxMessageBytes + 1];
        var bytes = await stream.ReadAtLeastAsync(data, data.Length, false, cancellation);
        if (bytes > Protocol.MaxMessageBytes) throw new IOException("The remote response exceeded the protocol size limit.");
        return JsonSerializer.Deserialize<T>(data.AsSpan(0, bytes), Protocol.Json)
            ?? throw new JsonException("Missing protocol response.");
    }
}
