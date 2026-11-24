FROM python:3.12-slim
# os-ken = maintained fork of the Ryu SDN framework (OpenStack). 2.11.x still ships osken-manager.
RUN pip install --no-cache-dir "os-ken==2.11.2"
WORKDIR /app
COPY grid_sdn.py ./
EXPOSE 6653 8080
CMD ["osken-manager", "--ofp-tcp-listen-port", "6653", "grid_sdn.py"]
