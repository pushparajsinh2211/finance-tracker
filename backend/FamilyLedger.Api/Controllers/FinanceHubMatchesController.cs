using System.Net.Http.Headers;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace FamilyLedger.Api.Controllers;

[Authorize]
[ApiController]
[Route("api/financehub/matches")]
public sealed class FinanceHubMatchesController : ControllerBase
{
    private readonly IHttpClientFactory _httpClientFactory;
    private readonly IConfiguration _configuration;

    public FinanceHubMatchesController(
        IHttpClientFactory httpClientFactory,
        IConfiguration configuration)
    {
        _httpClientFactory = httpClientFactory;
        _configuration = configuration;
    }

    [HttpGet]
    public Task<IActionResult> List(
        [FromQuery] string status = "suggested",
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 20,
        CancellationToken cancellationToken = default)
    {
        var normalizedStatus = status.Trim().ToLowerInvariant();
        if (normalizedStatus is not ("suggested" or "confirmed" or "rejected" or "all"))
            return Task.FromResult<IActionResult>(
                BadRequest(new { Message = "Choose a supported match status." }));
        if (page < 1 || pageSize is < 1 or > 50)
            return Task.FromResult<IActionResult>(
                BadRequest(new { Message = "Page must be positive and page size between 1 and 50." }));

        return SendRpcAsync(
            "list_financehub_transaction_matches",
            new
            {
                p_status = normalizedStatus,
                p_page = page,
                p_page_size = pageSize
            },
            cancellationToken);
    }

    [HttpPost("refresh")]
    public Task<IActionResult> Refresh(CancellationToken cancellationToken) =>
        SendRpcAsync("refresh_financehub_match_suggestions", new { }, cancellationToken);

    [HttpPost("{id:guid}/review")]
    public Task<IActionResult> Review(
        Guid id,
        [FromBody] ReviewFinanceHubMatchRequest request,
        CancellationToken cancellationToken)
    {
        var decision = request.Decision.Trim().ToLowerInvariant();
        if (decision is not ("confirmed" or "rejected"))
            return Task.FromResult<IActionResult>(
                BadRequest(new { Message = "Decision must be confirmed or rejected." }));

        return SendRpcAsync(
            "review_financehub_transaction_match",
            new { p_match_id = id, p_decision = decision },
            cancellationToken,
            StatusCodes.Status422UnprocessableEntity);
    }

    private async Task<IActionResult> SendRpcAsync(
        string functionName,
        object payload,
        CancellationToken cancellationToken,
        int failureStatus = StatusCodes.Status502BadGateway)
    {
        try
        {
            using var message = CreateRpcRequest(functionName, payload);
            var client = _httpClientFactory.CreateClient();
            using var response = await client.SendAsync(message, cancellationToken);
            var content = await response.Content.ReadAsStringAsync(cancellationToken);
            if (!response.IsSuccessStatusCode)
            {
                var status = (int)response.StatusCode >= 500
                    ? StatusCodes.Status502BadGateway
                    : failureStatus;
                return StatusCode(status, new { Message = "The transaction match request could not be completed." });
            }
            return Content(content, "application/json");
        }
        catch (InvalidOperationException ex)
        {
            return StatusCode(StatusCodes.Status503ServiceUnavailable, new { Message = ex.Message });
        }
        catch (Exception)
        {
            return StatusCode(
                StatusCodes.Status502BadGateway,
                new { Message = "The transaction matching service is temporarily unavailable." });
        }
    }

    private HttpRequestMessage CreateRpcRequest(string functionName, object payload)
    {
        var supabaseUrl = _configuration["Supabase:Url"];
        var anonKey = _configuration["Supabase:AnonKey"];
        var authorization = Request.Headers.Authorization.FirstOrDefault();
        if (string.IsNullOrWhiteSpace(supabaseUrl)
            || string.IsNullOrWhiteSpace(anonKey)
            || string.IsNullOrWhiteSpace(authorization))
            throw new InvalidOperationException("Supabase FinanceHub configuration is incomplete.");

        var request = new HttpRequestMessage(
            HttpMethod.Post,
            $"{supabaseUrl.TrimEnd('/')}/rest/v1/rpc/{functionName}");
        request.Headers.Authorization = AuthenticationHeaderValue.Parse(authorization);
        request.Headers.Add("apikey", anonKey);
        request.Content = JsonContent.Create(payload);
        return request;
    }
}

public sealed class ReviewFinanceHubMatchRequest
{
    public string Decision { get; set; } = "";
}
