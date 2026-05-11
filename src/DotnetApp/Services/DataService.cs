namespace DotnetApp.Services;

public class DataService
{
    public List<DataItem> GetItems()
    {
        return new List<DataItem>
        {
            new("item-1", "First Item", DateTime.UtcNow),
            new("item-2", "Second Item", DateTime.UtcNow),
            new("item-3", "Third Item", DateTime.UtcNow)
        };
    }
}

public record DataItem(string Id, string Name, DateTime CreatedAt);
