using System.Net.Http.Headers;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace FamilyLedger.Api.Controllers;

[Authorize]
[ApiController]
[Route("api/financehub/transactions")]
public sealed class FinanceHubLifecycleController : ControllerBase
{
    private readonly IHttpClientFactory _httpClientFactory;
    private readonly IConfiguration _configuration;

    public FinanceHubLifecycleController(
        IHttpClientFactory httpClientFactory,
        IConfiguration configuration)
    {
        _httpClientFactory = httpClientFactory;
        _configuration = configuration;
    }

    [HttpGet("{id:guid}/lifecycle-candidates")]
    public Task<IActionResult> Candidates(Guid id, CancellationToken cancellationToken) =>
        SendRpcAsync(
            "list_financehub_lifecycle_candidates",
            new { p_transaction_id = id },
            cancellationToken,
            StatusCodes.Status422UnprocessableEntity);

    [HttpPost("{id:guid}/lifecycle")]
    public Task<IActionResult> Update(
        Guid id,
        [FromBody] FinanceHubLifecycleRequest request,
        CancellationToken cancellationToken)
    {
        var action = request.Action.Trim().ToLowerInvariant();
        if (action is not ("mark_posted" or "mark_reversed" or "link_refund" or "convert_emi"))
            return Task.FromResult<IActionResult>(
                BadRequest(new { Message = "Choose a supported lifecycle action." }));

        return SendRpcAsync(
            "update_financehub_transaction_lifecycle",
            new
            {
                p_transaction_id = id,
                p_action = action,
                p_linked_transaction_id = request.LinkedTransactionId,
                p_lender_name = request.LenderName,
                p_monthly_emi = request.MonthlyEmi,
                p_tenure_months = request.TenureMonths,
                p_start_date = request.StartDate
            },
            cancellationToken,
            StatusCodes.Status422UnprocessableEntity);
    }

    private async Task<IActionResult> SendRpcAsync(
        string functionName,
        object payload,
        CancellationToken cancellationToken,
        int failureStatus)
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
                var status = (int)response.StatusCode >= 500
                    ? StatusCodes.Status502BadGateway
                    : failureStatus;
                return StatusCode(status, new { Message = "The transaction lifecycle update could not be completed." });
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
                new { Message = "The transaction lifecycle service is temporarily unavailable." });
        }
    }
}

public sealed class FinanceHubLifecycleRequest
{
    public string Action { get; set; } = "";
    public Guid? LinkedTransactionId { get; set; }
    public string? LenderName { get; set; }
    public decimal? MonthlyEmi { get; set; }
    public int? TenureMonths { get; set; }
    public DateOnly? StartDate { get; set; }
}
