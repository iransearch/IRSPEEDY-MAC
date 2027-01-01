"""Short byte-counted transfer on loopback. No customer data or external traffic."""
import asyncio
import json
import random
import time
from pathlib import Path


async def serve(reader, writer):
    try:
        while True:
            upload, download = map(int, (await reader.readline()).split())
            await reader.readexactly(upload)
            writer.write(bytes(download))
            await writer.drain()
    except (ValueError, asyncio.IncompleteReadError):
        pass
    finally:
        writer.close()
        await writer.wait_closed()


async def collect():
    server = await asyncio.start_server(serve, '127.0.0.1', 0)
    async with server:
        port = server.sockets[0].getsockname()[1]
        r, w = await asyncio.open_connection('127.0.0.1', port)
        series = []
        start = time.monotonic_ns()
        up, down = 0, 0
        for n in range(26):
            size = random.randint(50, 180) * 1024
            response = random.randint(190, 900) * 1024
            request = f'{size} {response}\n'.encode() + bytes(size)
            w.write(request)
            await w.drain()
            received = await r.readexactly(response)
            up += len(request)
            down += len(received)
            await asyncio.sleep(.2)
            elapsed = (time.monotonic_ns() - start) // 1000
            series.append([elapsed, f'STATS {up} {down} 0 0'])
        w.close()
        await w.wait_closed()
        Path('traffic.json').write_text(json.dumps(series))
        print(f'Loopback capture: {len(series)} records, TX={up}, RX={down}, elapsed={elapsed}us')


asyncio.run(collect())
