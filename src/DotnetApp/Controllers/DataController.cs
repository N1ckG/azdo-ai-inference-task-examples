using Microsoft.AspNetCore.Mvc;
using DotnetApp.Services;

namespace DotnetApp.Controllers;

[ApiController]
[Route("api/[controller]")]
public class DataController : ControllerBase
{
    private readonly DataService _dataService;

    public DataController(DataService dataService) => _dataService = dataService;

    [HttpGet]
    public IActionResult GetItems()
    {
        var items = _dataService.GetItems();
        var count = items.Count;
        return Ok(new { count, items });
    }
}
