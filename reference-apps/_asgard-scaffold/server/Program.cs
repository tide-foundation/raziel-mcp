// __APP__ — ASP.NET Core backend secured with TideCloak through Asgard.
// Generated from the Tide Agent Pack scaffold (reference-apps/_asgard-scaffold), modelled on the asgard
// examples StandardResourceDelegation and LockingUserDataWithTide (asgard main @ a77fd5a).
using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Tide.Asgard.AspNetCore.Authentication;
using Tide.Asgard.AspNetCore.Authentication.SetupHelpers;
using Tide.Asgard.AspNetCore.Authentication.TokenExchange;
// [lock]
using System.Text;
using Ork.Models;
using Tide.Asgard.Core.PolicyHelpers;
// [/lock]

var builder = WebApplication.CreateBuilder(args);

// The backend client's adapter config, written by `tide-asgard-realm.sh export` as {"Keycloak": {...}}.
// It holds a live enrollment_token, so it lives in its own gitignored file, not appsettings.json.
// (Asgard can also read the bare adapter JSON from the TIDECLOAK_JSON environment variable, when the
// Keycloak section has no realm.)
builder.Configuration.AddJsonFile("appsettings.Tide.json", optional: false, reloadOnChange: false);

// Asgard writes this backend's identity (two private keys, its certificate, the realm CA) relative to the
// PROCESS working directory by default. Pin them to the project folder so `dotnet run` from anywhere uses
// the same identity, and two backends never share one.
// Asgard writes the private keys with default (world-readable) permissions, so the folder is owner-only.
// The paths are read from the "Asgard" section (asgard 4f41371, TidecloakAdapter.cs / AsgardServices.cs).
// Keys left under "Keycloak" are ignored, and the private keys would land in the working directory.
var identityDir = Path.Combine(builder.Environment.ContentRootPath, ".tide-identity");
if (OperatingSystem.IsWindows()) Directory.CreateDirectory(identityDir);
else Directory.CreateDirectory(identityDir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
foreach (var (key, file) in new[] {
	("identity_key_path", "resource.key"), ("tide_key_path", "tide.key"), ("certificate_path", "resource.crt"),
	("root_ca_path", "root.crt"), ("certificate_request_path", "resource.csr") })
	builder.Configuration[$"Asgard:{key}"] ??= Path.Combine(identityDir, file);

builder.Services.AddControllers();
// AddAsgard validates TideCloak's EdDSA tokens with the Ed25519 key from the adapter config (stock .NET has
// no EdDSA, T-23). RequireTokenBinding is what makes a token's binding mandatory AND registers the rest of
// Asgard (IAspAsgardService, token exchange, mTLS enrollment). Never call AddAsgard() without it, and never
// with SupportBindings = 0: Asgard then accepts plain, replayable bearer tokens.
builder.AddAsgard(options => options.RequireHttpsMetadata = !builder.Environment.IsDevelopment())
	.RequireTokenBinding(options => options.SupportBindings = Binding.DPoP); // browsers call this API: DPoP-bound tokens only
builder.Services.AddProblemDetails(); // required by UseExceptionHandler (Asgard also registers it)
// [lock]
builder.Services.AddScoped<TidecloakPolicyProvider>(); // Asgard registers IPolicyProvider only, not this type
builder.Services.AddSingleton(new LockPolicy(
	Id: "__POLICY_ID__", // ids are global across realms (GAP-076) - keep it namespaced
	ContractId: "__CONTRACT_ID__"));
// [/lock]

var app = builder.Build();

app.UseExceptionHandler(); // Asgard reports errors through it as an Asgard-Exception header
app.UseDefaultFiles();     // the frontend, built into wwwroot/ by the client project
app.UseStaticFiles();
// The DPoP relay page the login enclave opens (iframe or pop-up) at
// /tide_dpop/iss/{hex(issuer)}/aud/{hex(public client)}/tide_dpop_auth.html.
// Asgard's UseTide_over_DPoP (formerly UseTideSecuredDPoP) served a page whose inline-script hash the
// enclave's CSP rejected, so login hung at "verification" (measured at asgard ad6298f; GAP-068). From asgard
// 8b5d81b it embeds this same known-good page with a matching CSP, but that is not measured yet. This serves the
// pack's known-good page (sha256 9d7844b9...a757) at the same path with the same headers. Never edit it -
// the enclave pins its script hash (AP-88).
var issuer = $"{builder.Configuration["Keycloak:auth-server-url"]?.TrimEnd('/')}/realms/{builder.Configuration["Keycloak:realm"]}";
var relayPrefix = $"/tide_dpop/iss/{Convert.ToHexString(System.Text.Encoding.UTF8.GetBytes(issuer))}" +
	$"/aud/{Convert.ToHexString(System.Text.Encoding.UTF8.GetBytes("__FRONTEND_CLIENT__"))}"; // the PUBLIC client's id
var relayPage = Path.Combine(builder.Environment.ContentRootPath, "tide_dpop_auth.html");
// The enclave's CSP allows only this inline-script hash. Check it at startup: a wrong copy otherwise
// shows up much later as a login that hangs at "verification".
const string RelayScriptHash = "sha256-utc6UrebuHOyLd/2aiMXS/p1EDy9UZBDe/XEMKDw9Mc=";
var relayScripts = System.Text.RegularExpressions.Regex.Matches(File.ReadAllText(relayPage),
	@"<script(?![^>]*\bsrc=)[^>]*>(.*?)</script>", System.Text.RegularExpressions.RegexOptions.Singleline);
if (relayScripts.Count != 1 || "sha256-" + Convert.ToBase64String(System.Security.Cryptography.SHA256.HashData(
		System.Text.Encoding.UTF8.GetBytes(relayScripts[0].Groups[1].Value))) != RelayScriptHash)
	throw new InvalidOperationException($"{relayPage} is not the known-good DPoP relay page (its inline script must hash to " +
		$"{RelayScriptHash}). Write it again from tide_dpop_asset without editing it (AP-88, GAP-068).");
app.Use(async (context, next) =>
{
	// hex case differs between producers (the enclave sends lowercase), so compare case-insensitively
	if (HttpMethods.IsGet(context.Request.Method)
		&& string.Equals(context.Request.Path.Value, relayPrefix + "/tide_dpop_auth.html", StringComparison.OrdinalIgnoreCase))
	{
		context.Response.ContentType = "text/html; charset=utf-8";
		context.Response.Headers.ContentSecurityPolicy = "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'";
		context.Response.Headers["Allow-CSP-From"] = "*"; // lets the enclave apply its own (hash-pinned) CSP
		// never cached: a browser that once loaded a stale copy (e.g. Asgard's) would otherwise keep it,
		// because static files without Cache-Control are cached heuristically (measured)
		context.Response.Headers.CacheControl = "no-store";
		await context.Response.SendFileAsync(relayPage);
		return;
	}
	await next();
});
app.UseAuthentication();
app.UseAuthorization();
app.MapControllers();
app.MapFallbackToFile("index.html");

app.Run();

/// <summary>
/// Server-side role checks. [Authorize] and [RequireExchangeApproval] prove who the caller is and that
/// they delegated to this backend - they are NOT authorization. Roles are read from the validated token.
/// </summary>
static class TideRoles
{
	public static bool HasRealmRole(this ClaimsPrincipal user, string role) =>
		user.FindAll("realm_access").Any(c => ContainsRole(c.Value, role));

	public static bool HasClientRole(this ClaimsPrincipal user, string clientId, string role) =>
		user.FindAll("resource_access").Any(c =>
		{
			try
			{
				using var doc = JsonDocument.Parse(c.Value);
				return doc.RootElement.TryGetProperty(clientId, out var client) && ContainsRole(client.GetRawText(), role);
			}
			catch (JsonException) { return false; }
		});

	static bool ContainsRole(string json, string role)
	{
		try
		{
			using var doc = JsonDocument.Parse(json);
			return doc.RootElement.TryGetProperty("roles", out var roles)
				&& roles.ValueKind == JsonValueKind.Array
				&& roles.EnumerateArray().Any(r => r.GetString() == role);
		}
		catch (JsonException) { return false; }
	}
}

[Authorize] // a valid TideCloak token AND a valid DPoP proof
[ApiController]
[Route("api")]
public class MeController : ControllerBase
{
	// Plain authenticated endpoint - no delegation needed. Use it to check login + DPoP end to end.
	[HttpGet("me")]
	public IActionResult Me() => Ok(new
	{
		username = User.FindFirst("preferred_username")?.Value,
		subject = User.FindFirst(ClaimTypes.NameIdentifier)?.Value ?? User.FindFirst("sub")?.Value,
	});
}
// [delegation]

[Authorize]
[RequireExchangeApproval(ApprovalRequirement.Basic)] // the caller must delegate to this backend first - answers 401 until their browser has
[ApiController]
[Route("api/delegated")]
public class DelegatedController(IAspAsgardService asgard, IHttpClientFactory httpClientFactory) : ControllerBase
{
	// The backend calls TideCloak AS THE USER. The exchanged token is bound to this backend's mTLS
	// certificate (cnf x5t#S256), so it only works through the "Tidecloak" client AddAsgard registers.
	// TideCloak applies the USER's roles: this example needs realm-management view-users + query-users.
	// Replace the call with what your backend must do on the user's behalf.
	[HttpGet("users")]
	public async Task<IActionResult> Users()
	{
		var tidecloak = httpClientFactory.CreateClient("Tidecloak");
		tidecloak.DefaultRequestHeaders.Authorization = new("Bearer", await asgard.ExchangeContextTokenForApplicationToken());

		using var response = await tidecloak.GetAsync($"/admin/realms/{asgard.GetSettings().RealmName}/users");
		return new ContentResult
		{
			StatusCode = (int)response.StatusCode,
			Content = await response.Content.ReadAsStringAsync(),
			ContentType = response.Content.Headers.ContentType?.ToString(),
		};
	}
}
// [/delegation]
// [lock]

public record LockPolicy(string Id, string ContractId);
public record LockRequest(string Text);
public record UnlockRequest(string Cipher); // base64, as POST /api/lock returned it

[Authorize]
[ApiController]
[Route("api")]
public class LockController(IAspAsgardService asgard, TidecloakPolicyProvider policies, LockPolicy policy) : ControllerBase
{
	// Deploy the policy data is locked under. ADMIN ONLY (AP-91): TideCloak itself lets any logged-in user
	// file a policy. On an IGA realm this returns a change request the tide-realm-admin quorum must approve.
	[RequireExchangeApproval(ApprovalRequirement.Basic)]
	[HttpPost("admin/lock-policy")]
	public async Task<IActionResult> DeployPolicy()
	{
		if (!User.HasRealmRole("__ADMIN_ROLE__")) return Forbid();

		policies.SetAuthentication(await asgard.ExchangeContextTokenForApplicationToken());
		if (await policies.GetPolicy(policy.Id) is not null) return Ok(new { policy = policy.Id, state = "live" });

		var builder = new PolicyBuilder(asgard.GetSettings().VendorId, policy.ContractId);
		builder.BypassExplicitUserConsent(); // IMPLICIT - backend encryption cannot wait for approvers
		builder.UseForEncyption();           // sic: the SDK spells it "Encyption" - serves Lock()
		builder.UseForDecryption();          // serves Unlock(). Without it every unlock is refused by the ORKs
		// [lock-relationship]
		// RelationshipAttestation:1 - only holders of the realm role "__USER_ROLE__" (the policy's subject)
		// may lock (with _tide_encryptor) or unlock (with _tide_decryptor) data for this record. Every item's ONLY tag is the
		// assignmentId. On ORK main since c69fc4f6 (2026-10-16); older ORK builds do not have it.
		builder.AddParameter("subjectType", "Role");
		builder.AddParameter("subjectId", "__USER_ROLE__");      // realm role; add "clientId" for a client role
		builder.AddParameter("assignmentId", "__LOCK_TAG__");
		builder.AddParameter("roles", "[\"_tide_encryptor\",\"_tide_decryptor\"]"); // a JSON STRING, not an array
		// [/lock-relationship]
		// [lock-tag-roles]
		// SimpleTagBasedDecryption:1 - the caller must hold realm role "_tide_<tag>.encrypt" for EVERY tag to
		// lock, and "_tide_<tag>.decrypt" to unlock (here _tide___LOCK_TAG__.*). No params. On ORK main.
		// [/lock-tag-roles]
		var changeRequestId = await policies.AddPolicyWithChangeRequest(policy.Id, builder.BuildPolicy());

		return changeRequestId is null
			? Ok(new { policy = policy.Id, state = "live" })
			: Accepted(new { policy = policy.Id, state = "awaiting-approval", changeRequestId });
	}

	// Lock the caller's data. The backend encrypts locally under the realm key and the ORKs threshold-sign
	// a proof binding the tags to the policy. The realm's private key never exists in full anywhere.
	[RequireExchangeApproval(ApprovalRequirement.TideEnabled)] // also signed by the user's Tide session key
	[HttpPost("lock")]
	public async Task<IActionResult> Lock(LockRequest request)
	{
		if (!User.HasRealmRole("__USER_ROLE__")) return Forbid();

		policies.SetAuthentication(await asgard.ExchangeContextTokenForApplicationToken());
		if (await policies.GetPolicy(policy.Id) is null)
			return Conflict(new { error = "policy-not-deployed", detail = $"An admin must deploy '{policy.Id}' (POST /api/admin/lock-policy) and approve its change request." });

		var options = new LockOptions().AddItemToLock(new ItemToLock
		{
			ItemId = "text",
			Tags = ["__LOCK_TAG__"], // bound into the cipher; the policy's contract judges them (keep it ONE tag)
			Data = Encoding.UTF8.GetBytes(request.Text),
		});
		var response = await asgard.CreateLockContext().UsePolicy(policy.Id).Lock(options);

		// Store the cipher, never the plaintext.
		return Ok(new { policy = policy.Id, cipher = Convert.ToBase64String(response.GetLockedItemById("text").Cipher.Span) });
	}

	// Unlock a cipher for the caller. The ORKs check the policy and the caller's roles, and each returns a
	// partial decryption of the item key; Asgard combines them and decrypts HERE, on this backend. So the
	// plaintext exists in this process: check the caller first, and return it only to them.
	[RequireExchangeApproval(ApprovalRequirement.TideEnabled)] // the network needs the user's Tide-signed approval
	[HttpPost("unlock")]
	public async Task<IActionResult> Unlock(UnlockRequest request)
	{
		if (!User.HasRealmRole("__USER_ROLE__")) return Forbid();

		byte[] cipher;
		try { cipher = Convert.FromBase64String(request.Cipher); }
		catch (FormatException) { return BadRequest(new { error = "cipher-not-base64" }); }

		var options = new UnlockOptions().AddItemToUnlock(new ItemToUnlock
		{
			ItemId = "text",
			Tags = ["__LOCK_TAG__"], // EXACTLY the tags it was locked with: they are signed into the cipher
			Data = cipher,
		});
		var response = await asgard.CreateLockContext().UsePolicy(policy.Id).Unlock(options);

		return Ok(new { text = Encoding.UTF8.GetString(response.GetUnlockedItemById("text").PlainText.Span) });
	}
}
// [/lock]
