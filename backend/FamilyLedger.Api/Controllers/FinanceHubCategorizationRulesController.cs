using System.Net.Http.Headers;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace FamilyLedger.Api.Controllers;

[Authorize]
[ApiController]
[Route("api/financehub/categorization-rules")]
public sealed class FinanceHubCategorizationRulesController : ControllerBase
{
    private static readonly string[] Fields =
        ["merchant", "narration", "upi_handle", "amount", "account"];
    private static readonly string[] Operators = ["contains", "equals"];

    private readonly IHttpClientFactory _httpClientFactory;
    private readonly IConfiguration _configuration;

    public FinanceHubCategorizationRulesController(
        IHttpClientFactory httpClientFactory,
        IConfiguration configuration)
    {
        _httpClientFactory = httpClientFactory;
        _configuration = configuration;
    }

    [HttpGet]
    public Task<IActionResult> List(CancellationToken cancellationToken) =>
        SendRpcAsync("list_categorization_rules", new { }, cancellationToken);

    [HttpPost("preview")]
    public Task<IActionResult> Preview(
        [FromBody] PreviewCategorizationRuleRequest request,
        CancellationToken cancellationToken)
    {
        var validation = ValidateMatch(request.Match);
        return validation is null
            ? SendRpcAsync(
                "preview_categorization_rule",
                new { p_match_definition = request.Match, p_limit = 25 },
                cancellationToken,
                StatusCodes.Status422UnprocessableEntity)
            : Task.FromResult<IActionResult>(BadRequest(new { Message = validation }));
    }

    [HttpPost]
    public Task<IActionResult> Create(
        [FromBody] CreateCategorizationRuleRequest request,
        CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(request.Name) || request.Name.Trim().Length > 80)
            return Task.FromResult<IActionResult>(
                BadRequest(new { Message = "Rule name must be between 1 and 80 characters." }));
        if (request.CategoryId == Guid.Empty)
            return Task.FromResult<IActionResult>(
                BadRequest(new { Message = "Choose a category." }));

        var validation = ValidateMatch(request.Match);
        return validation is null
            ? SendRpcAsync(
                "create_categorization_rule",
                new
                {
                    p_name = request.Name.Trim(),
                    p_match_definition = request.Match,
                    p_category_id = request.CategoryId,
                    p_apply_existing = request.ApplyExisting
                },
                cancellationToken,
                StatusCodes.Status422UnprocessableEntity)
            : Task.FromResult<IActionResult>(BadRequest(new { Message = validation }));
    }

    [HttpPatch("{id:guid}/enabled")]
    public Task<IActionResult> SetEnabled(
        Guid id,
        [FromBody] SetCategorizationRuleEnabledRequest request,
        CancellationToken cancellationToken) =>
        SendRpcAsync(
            "set_categorization_rule_enabled",
            new { p_rule_id = id, p_enabled = request.Enabled },
            cancellationToken,
            StatusCodes.Status422UnprocessableEntity);

    [HttpPost("{id:guid}/apply")]
    public Task<IActionResult> Apply(Guid id, CancellationToken cancellationToken) =>
        SendRpcAsync(
            "apply_categorization_rule",
            new { p_rule_id = id },
            cancellationToken,
            StatusCodes.Status422UnprocessableEntity);

    [HttpDelete("{id:guid}")]
    public Task<IActionResult> Delete(Guid id, CancellationToken cancellationToken) =>
        SendRpcAsync(
            "delete_categorization_rule",
            new { p_rule_id = id },
            cancellationToken,
            StatusCodes.Status422UnprocessableEntity);

    private static string? ValidateMatch(CategorizationRuleMatchRequest? match)
    {
        if (match is null || !Fields.Contains(match.Field))
            return "Choose a supported match field.";
        if (!Operators.Contains(match.Operator))
            return "Choose a supported match operator.";
        if (string.IsNullOrWhiteSpace(match.Value) || match.Value.Trim().Length > 120)
            return "Match value must be between 1 and 120 characters.";
        if (match.Field is "amount" or "account" && match.Operator != "equals")
            return "Amount and account rules require an exact match.";
        if (match.Field == "amount"
            && (!decimal.TryParse(match.Value, out var amount) || amount < 0))
            return "Enter a valid non-negative amount.";
        if (match.Field == "account" && !Guid.TryParse(match.Value, out _))
            return "Choose a valid account.";
        return null;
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
                return StatusCode(status, new { Message = "The categorization rule request could not be completed." });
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
                new { Message = "The categorization rule service is temporarily unavailable." });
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

public sealed class CategorizationRuleMatchRequest
{
    public string Field { get; set; } = "";
    public string Operator { get; set; } = "";
    public string Value { get; set; } = "";
}

public sealed class PreviewCategorizationRuleRequest
{
    public CategorizationRuleMatchRequest? Match { get; set; }
}

public sealed class CreateCategorizationRuleRequest
{
    public string Name { get; set; } = "";
    public CategorizationRuleMatchRequest? Match { get; set; }
    public Guid CategoryId { get; set; }
    public bool ApplyExisting { get; set; }
}

public sealed class SetCategorizationRuleEnabledRequest
{
    public bool Enabled { get; set; }
}
