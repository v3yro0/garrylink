using System.Net;
using System.Text.Json;

namespace GLink.Networking;

public sealed record DirectoryEndpoint(string Origin, string? Pin = null)
{
    public static async Task<DirectoryEndpoint> Find(CancellationToken stop)
    {
        var origin = Environment.GetEnvironmentVariable("GLINK_DIRECTORY_URL");
        if (!string.IsNullOrWhiteSpace(origin))
            return new DirectoryEndpoint(origin, Environment.GetEnvironmentVariable("GLINK_DIRECTORY_PIN"));
        using var client = SecureHttp.Client(new Uri("https://raw.githubusercontent.com/"), null);
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(stop);
        deadline.CancelAfter(TimeSpan.FromSeconds(5));
        using var response = await client.GetAsync("v3yro0/garrylink/main/directory.json",
            HttpCompletionOption.ResponseHeadersRead, deadline.Token);
        if (response.StatusCode == HttpStatusCode.NotFound)
            throw new IOException("No public directory has been deployed for this release. LAN and Direct IP are available.");
        response.EnsureSuccessStatusCode();
        var endpoint = await SecureHttp.Read<DirectoryEndpoint>(response, deadline.Token);
        if (!Uri.TryCreate(endpoint.Origin, UriKind.Absolute, out var uri) || uri.Scheme != "https")
            throw new IOException("Invalid public directory configuration.");
        return endpoint;
    }
}
