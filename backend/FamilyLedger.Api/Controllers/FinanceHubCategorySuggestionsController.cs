using System.Net.Http.Headers;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace FamilyLedger.Api.Controllers;

[Authorize]
[ApiController]
[Route("api/financehub/insights/categories")]
public sealed class FinanceHubCategorySuggestionsController : ControllerBase
{
    private readonly IHttpClientFactory _httpClientFactory;
    private readonly IConfiguration _configuration;

    public FinanceHubCategorySuggestionsController(
        IHttpClientFactory httpClientFactory,
        IConfiguration configuration)
    {
        _httpClientFactory = httpClientFactory;
        _configuration = configuration;
    }

    [HttpGet]
    public Task<IActionResult> List(
        [FromQuery] string status = "active",
        CancellationToken cancellationToken = default)
    {
        var normalizedStatus = status.Trim().ToLowerInvariant();
        if (normalizedStatus is not ("active" or "dismissed" or "all"))
            return Task.FromResult<IActionResult>(
                BadRequest(new { Message = "Status must be active, dismissed or all." }));

        return SendRpcAsync(
            "list_financehub_category_suggestions",
            new { p_status = normalizedStatus },
            cancellationToken);
    }

    [HttpPost("status")]
    public Task<IActionResult> SetStatus(
        [FromBody] CategorySuggestionStatusRequest request,
        CancellationToken cancellationToken)
    {
        var status = request.Status.Trim().ToLowerInvariant();
        if (status is not ("active" or "dismissed"))
            return Task.FromResult<IActionResult>(
                BadRequest(new { Message = "Status must be active or dismissed." }));

        return SendRpcAsync(
            "set_financehub_category_suggestion_status",
            new { p_transaction_id = request.TransactionId, p_status = status },
            cancellationToken,
            StatusCodes.Status422UnprocessableEntity);
    }

    [HttpPost("accept")]
    public Task<IActionResult> Accept(
        [FromBody] CategorySuggestionAcceptRequest request,
        CancellationToken cancellationToken) =>
        SendRpcAsync(
            "accept_financehub_category_suggestion",
            new
            {
                p_transaction_id = request.TransactionId,
                p_expected_category_id = request.CategoryId
            },
            cancellationToken,
            StatusCodes.Status422UnprocessableEntity);

    private async Task<IActionResult> SendRpcAsync(
        string functionName,
        object payload,
        CancellationToken cancellationToken,
        int failureStatus = StatusCodes.Status502BadGateway)
    {
        try
        {
            var supabaseUrl = _configuration["Supabase:Url"];
            var anonKey = _configuration["Supabase:AnonKey"];
            var authorization = Request.Headers.Authorization.FirstOrDefault();
            if (string.IsNullOrWhiteSpace(supabaseUrl)
                || string.IsNullOrWhiteSpace(anonKey)
                || string.IsNullOrWhiteSpace(authorization))
                throw new InvalidOperationException("Supabase FinanceHub configuration is incomplete.");

            using var message = new HttpRequestMessage(
                HttpMethod.Post,
                $"{supabaseUrl.TrimEnd('/')}/rest/v1/rpc/{functionName}");
            message.Headers.Authorization = AuthenticationHeaderValue.Parse(authorization);
            message.Headers.Add("apikey", anonKey);
            message.Content = JsonContent.Create(payload);

            var client = _httpClientFactory.CreateClient();
            using var response = await client.SendAsync(message, cancellationToken);
            var content = await response.Content.ReadAsStringAsync(cancellationToken);
            if (!response.IsSuccessStatusCode)
            {
                var responseStatus = (int)response.StatusCode >= 500
                    ? StatusCodes.Status502BadGateway
                    : failureStatus;
                return StatusCode(responseStatus, new
                {
                    Message = "The category suggestion request could not be completed."
                });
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
                new { Message = "Category suggestions are temporarily unavailable." });
        }
    }
}

public sealed class CategorySuggestionStatusRequest
{
    public Guid TransactionId { get; set; }
    public string Status { get; set; } = "";
}

public sealed class CategorySuggestionAcceptRequest
{
    public Guid TransactionId { get; set; }
    public Guid CategoryId { get; set; }
}
